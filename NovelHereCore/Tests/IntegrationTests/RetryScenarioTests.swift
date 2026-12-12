import CoreModel
import Foundation
import Testing
import TTSConfig
import TTSControl
import TTSPlanning

// PLAN 12 "Deterministic simulations", across modules: a scripted link drives the gate, the
// planner, the limiter and the ledger together (`ListeningRig`). Every scenario asserts the
// two invariants of PLAN 6.5 and 6.7 rule 1 (at most 18 request starts in any rolling 60 s
// per key; no text request without a path) and then bounds text requests, counted
// characters lost and cloud audio delivered. Set NH_SIM_REPORT=1 to print the figures.

private func report(_ name: String, _ figures: @autoclosure () -> String) {
    guard ProcessInfo.processInfo.environment["NH_SIM_REPORT"] != nil else { return }
    print("[scenario] \(name): \(figures())")
}

extension ListeningRig {
    /// The invariants every scenario must keep, and the books must agree: what the ledger
    /// holds is what the gate settled.
    func expectInvariants(sourceLocation: SourceLocation = #_sourceLocation) async {
        #expect(violations.isEmpty, "\(violations.prefix(5))", sourceLocation: sourceLocation)
        #expect(mostStartsInAnyMinute <= 18, sourceLocation: sourceLocation)
        #expect(leastLimiterRoom >= 0, sourceLocation: sourceLocation)
        #expect(gateWakeTimesWhileNoPath == 0, sourceLocation: sourceLocation)
        let totals = await ledgerTotals()
        #expect(totals.lost == lostCounted, sourceLocation: sourceLocation)
        #expect(totals.committed == receivedCounted, sourceLocation: sourceLocation)
        #expect(totals.committed + totals.lost + totals.pending + releasedCounted == boughtCounted, sourceLocation: sourceLocation)
    }

    var summary: String {
        "texts \(texts.count), checks \(checks.count), lost \(lostCounted) in \(losses.count), received \(receivedCounted), "
            + "cloud audio \(Int(cloudAudioSeconds)) s, on-device voice \(localVoiceSeconds) s, waiting \(waitingSeconds) s, "
            + "underruns \(underruns.count), busiest minute \(mostStartsInAnyMinute), least limiter room \(leastLimiterRoom)"
    }

    func summary(from start: TimeInterval, to end: TimeInterval) -> String {
        let sent = texts(from: start, to: end)
        return "texts \(sent.count) (\(sent.reduce(0) { $0 + $1.counted }) counted), checks \(checks(from: start, to: end)), "
            + "lost \(lost(from: start, to: end)) in \(lossCount(from: start, to: end)), "
            + "cloud audio \(Int(cloudAudio(from: start, to: end))) s"
    }
}

/// Time the listener has been at steady state before the script turns bad: the 10-minute
/// buffer is full by then.
private let warmUp: TimeInterval = 300

@Suite struct NoPathScenarios {
    /// PLAN 12: "3 minutes with no path (zero requests of any kind)".
    @Test func threeMinutesWithNoPathSendNothingAtAll() async {
        var link = LinkScript()
        link.path = { (warmUp..<warmUp + 180).contains($0) ? .none : .rigWifi }
        link.works = { !(warmUp..<warmUp + 180).contains($0) }
        let rig = ListeningRig(link: link)
        await rig.run(until: warmUp - 1)
        let bufferBefore = rig.storedAheadSeconds
        #expect(bufferBefore > 540)                       // the 10-minute buffer is there
        #expect(rig.state == .healthy)

        await rig.run(until: warmUp + 179)
        #expect(rig.state == .offline)
        // Nothing of any kind while there is no path: no text, no check, no timer.
        #expect(rig.texts(from: warmUp, to: warmUp + 180).isEmpty)
        #expect(rig.checks(from: warmUp, to: warmUp + 180) == 0)
        #expect(rig.gateWakeTimesWhileNoPath == 0)

        await rig.run(until: warmUp + 180 + 120)
        // The path coming back leads to one check, then one small piece, then growing sizes.
        let after = rig.texts(from: warmUp + 180, to: .infinity)
        #expect(rig.checks(from: warmUp + 180, to: warmUp + 181) == 1)
        #expect((after.first?.characters ?? .max) <= 80)
        #expect((after.first?.time ?? .infinity) < warmUp + 181)
        #expect(rig.storedAheadSeconds > 540)             // and the missing audio is back
        // Playback never noticed.
        #expect(rig.localVoiceSeconds == 0)
        #expect(rig.underruns.isEmpty)
        await rig.expectInvariants()
        report("3 min no path, 1.0x", "during: \(rig.summary(from: warmUp, to: warmUp + 180)); "
            + "2 min after: \(rig.summary(from: warmUp + 180, to: warmUp + 300)); whole run: \(rig.summary)")
    }

    /// PLAN 6.7 "Your elevator scenario": 3 minutes offline, 10-minute buffer, 1.5x. No
    /// on-device voice, at most the one request already in flight is lost, and the missing
    /// audio is restored in under a minute. Run for many moments at which the signal dies,
    /// most of them while a request is in flight, and both ways an elevator looks to the
    /// phone: no path at all, and Wi-Fi still shown with nothing getting through.
    @Test(arguments: [true, false])
    func elevatorRideAtOnePointFiveSpeed(pathGoesAway: Bool) async {
        var options = ListeningRig.Options()
        options.speed = 1.5
        // When does the steady state send its requests? The signal is made to die shortly
        // after three of them left, and at three moments when nothing is in flight.
        let dry = ListeningRig(options: options)
        await dry.run(until: warmUp + 300)
        let sends = dry.texts(from: warmUp, to: .infinity).prefix(3).map(\.time)
        #expect(sends.count == 3)
        let starts = sends.flatMap { send in [0.5, 2, 4, 6].map { send + $0 } } + sends.map { $0 - 20 }

        var mostLostRequests = 0
        var mostLostCounted = 0
        var slowestRefill: TimeInterval = 0
        var ridesWithARequestInFlight = 0
        var checksDuring = 0
        for start in starts {
            let ride = start..<start + 180
            var link = LinkScript()
            link.works = { !ride.contains($0) }
            if pathGoesAway { link.path = { ride.contains($0) ? .none : .rigWifi } }
            let rig = ListeningRig(options: options, link: link)
            await rig.run(until: start - 0.25)
            let bufferBefore = rig.storedAheadSeconds
            #expect(bufferBefore > 500)
            if rig.textsInFlight > 0 { ridesWithARequestInFlight += 1 }
            #expect(rig.textsInFlight <= 1)

            await rig.run(until: ride.upperBound - 0.25)
            if pathGoesAway {
                // No path: nothing of any kind.
                #expect(rig.texts(from: ride.lowerBound, to: ride.upperBound).isEmpty)
                #expect(rig.checks(from: ride.lowerBound, to: ride.upperBound) == 0)
            } else {
                // Wi-Fi shown, nothing gets through: the pre-flight check fails, so no text
                // leaves and only free checks follow.
                #expect(rig.texts(from: ride.lowerBound + RetryDefaults.hostSilenceBeforeCheckSeconds, to: ride.upperBound).isEmpty)
                #expect(rig.checks.filter { ride.contains($0.time) }.allSatisfy { !$0.passed })
                checksDuring = max(checksDuring, rig.checks(from: ride.lowerBound, to: ride.upperBound))
            }

            // "On the path change or the first passed check ... the missing audio is restored
            // in under a minute": back to what it was before the ride.
            var refilledAfter: TimeInterval?
            var time = ride.upperBound
            while time < ride.upperBound + 200, refilledAfter == nil {
                await rig.run(until: time)
                if rig.storedAheadSeconds >= bufferBefore - 10,
                   let passed = rig.checks.first(where: { $0.passed && $0.time >= ride.upperBound }) {
                    refilledAfter = time - passed.time
                }
                time += 1
            }
            #expect(refilledAfter != nil)
            slowestRefill = max(slowestRefill, refilledAfter ?? .infinity)

            // No fallback voice, no gap in playback.
            #expect(rig.localVoiceSeconds == 0)
            #expect(rig.underruns.isEmpty)
            #expect(rig.waitingSeconds < 3)                // the cold start only
            // At most the one request that was in flight when the signal died is lost.
            let lostRequests = rig.losses.count
            #expect(lostRequests <= 1)
            #expect(rig.lostCounted == rig.lost(from: ride.lowerBound, to: ride.lowerBound + 15))
            mostLostRequests = max(mostLostRequests, lostRequests)
            mostLostCounted = max(mostLostCounted, rig.lostCounted)
            await rig.expectInvariants()
        }
        #expect(ridesWithARequestInFlight >= 9)
        #expect(mostLostRequests == 1)
        #expect(slowestRefill < 60)
        report("elevator 3 min, 10-min buffer, 1.5x, \(pathGoesAway ? "no path" : "Wi-Fi shown but dead") (\(starts.count) start times)",
               "a request was in flight when the signal died in \(ridesWithARequestInFlight) rides; most requests lost \(mostLostRequests); "
                + "most counted lost \(mostLostCounted); slowest refill \(slowestRefill) s after the first passed check; "
                + "most checks during a ride \(checksDuring); on-device voice 0 s")
    }
}

@Suite struct DeadLinkScenarios {
    /// PLAN 12: "30 minutes with the path 'satisfied' but no internet (zero text requests)".
    /// The phone shows Wi-Fi; nothing gets through. A text request can still leave in the
    /// first 10 s, while the last byte from the host is that fresh (rule 2b); after that the
    /// pre-flight check fails and only free checks follow.
    @Test func thirtyMinutesSatisfiedButDead() async {
        let dead = warmUp..<warmUp + 1800
        var link = LinkScript()
        link.works = { !dead.contains($0) }
        let rig = ListeningRig(link: link)
        await rig.run(until: dead.upperBound - 0.25)

        let during = rig.texts(from: dead.lowerBound, to: dead.upperBound)
        #expect(rig.texts(from: dead.lowerBound + RetryDefaults.hostSilenceBeforeCheckSeconds, to: dead.upperBound).isEmpty)
        #expect(during.count <= 1)
        #expect(rig.lossCount(from: dead.lowerBound, to: dead.upperBound) <= 1)
        let checksDuring = rig.checks(from: dead.lowerBound, to: dead.upperBound)
        #expect(checksDuring > 20 && checksDuring < 80)
        #expect(rig.checks.filter { dead.contains($0.time) }.allSatisfy { !$0.passed })
        // The buffer covers ten minutes of it; the on-device voice the rest.
        #expect((rig.localVoiceStarts.first ?? 0) > dead.lowerBound + 540)
        #expect(rig.localVoiceSeconds > 1100 && rig.localVoiceSeconds < 1260)

        // The internet comes back with no path event: the next check finds it.
        await rig.run(until: dead.upperBound + 180)
        let back = (rig.returnsToCloud.first ?? .infinity) - dead.upperBound
        #expect(back < 75)                                 // checks are 60 s apart by now
        #expect(rig.mode == .cloud)
        await rig.expectInvariants()
        report("30 min satisfied but dead, 1.0x", "during: \(rig.summary(from: dead.lowerBound, to: dead.upperBound)); "
            + "on-device voice from \(rig.localVoiceStarts.first.map { $0 - dead.lowerBound } ?? -1) s into it, \(rig.localVoiceSeconds) s in all; "
            + "cloud voice back \(back) s after the internet; whole run: \(rig.summary)")
    }

    /// PLAN 12: "a link where the check passes but responses are cut". Here no response
    /// comes back at all once the text has left: the worst case of rule 4. From steady
    /// state, so the first loss is a full-size piece.
    @Test func checkPassesButNoAudioArrives() async {
        var link = LinkScript()
        link.stallAfterBytes = { $0 >= warmUp ? 0 : nil }
        var options = ListeningRig.Options()
        options.sentenceCount = 2600                      // three hours of text
        let rig = ListeningRig(options: options, link: link)
        await rig.run(until: warmUp + 3 * 3600)

        let firstHour = rig.texts(from: warmUp, to: warmUp + 3600)
        let secondHour = rig.texts(from: warmUp + 3600, to: warmUp + 7200)
        let thirdHour = rig.texts(from: warmUp + 7200, to: warmUp + 10800)
        // One full-size piece is lost before the link is known to be bad; every piece
        // after it is at most 80 characters (or one sentence), on rule 4's gap ladder.
        let small = rig.texts(from: warmUp, to: .infinity).dropFirst()
        #expect(small.allSatisfy { $0.characters <= 80 })
        #expect(small.allSatisfy { $0.state == .degraded })
        let gaps = zip(small, small.dropFirst()).map { $1.time - $0.time }
        #expect(gaps.prefix(5).map { ($0 / 5).rounded() * 5 } == [25, 70, 310, 910, 1810])
        #expect(firstHour.count <= 7)
        #expect(secondHour.count <= 2 && thirdHour.count <= 2)
        // PLAN rule 6: about 1,200 counted in the first hour (plus the piece that found
        // out), about 400 an hour afterward.
        let firstLoss = rig.losses.first?.counted ?? 0
        #expect(rig.lost(from: warmUp, to: warmUp + 3600) - firstLoss <= 1200)
        #expect(rig.lost(from: warmUp + 3600, to: warmUp + 7200) <= 450)
        #expect(rig.lost(from: warmUp + 7200, to: warmUp + 10800) <= 450)
        // Every text request had a passed check just before it. While the on-device voice
        // stands in, the free check also runs inside the gaps, once a minute (decision 80);
        // on this link it always passes, so it grants no early attempt and the gaps above are
        // the ladder's.
        let sent = rig.texts(from: warmUp, to: .infinity)
        #expect(sent.allSatisfy { text in rig.checks.contains { $0.passed && $0.time <= text.time && $0.time >= text.time - 5 } })
        #expect(rig.checks.filter { $0.time >= warmUp }.allSatisfy { $0.passed })
        await rig.expectInvariants()
        report("check passes, no audio arrives, 3 h", "hour 1: \(rig.summary(from: warmUp, to: warmUp + 3600)) "
            + "(first loss \(firstLoss)); hour 2: \(rig.summary(from: warmUp + 3600, to: warmUp + 7200)); "
            + "hour 3: \(rig.summary(from: warmUp + 7200, to: warmUp + 10800)); gaps \(gaps.map { Int($0) }); "
            + "on-device voice \(rig.localVoiceSeconds) s")
    }

    /// The same kind of link met on a cold start, with responses cut after 50 KB (about 8 s
    /// of audio): the staged buying of PLAN 6.2 keeps the first loss small. Nothing of a cut
    /// response is kept (decision 81), so the first loss is the whole first piece.
    @Test func responsesCutAfterFiftyKilobytesFromAColdStart() async {
        var link = LinkScript()
        link.stallAfterBytes = { _ in 50_000 }
        let rig = ListeningRig(link: link)
        await rig.run(until: 3600)

        let firstLoss = rig.losses.first?.counted ?? 0
        // A first piece: the first request size (design-2 §2.1; build 1's 12 s piece was
        // about 60), with at most one long sentence taken along by the minimum share.
        #expect((rig.texts.first?.characters ?? .max) <= FirstRequestSize.defaultCharacters + RequestSize.longestSentenceCharacters)
        #expect(firstLoss > 0 && firstLoss <= (rig.texts.first?.counted ?? 0))
        // At most 80 while the link is unproven; a clean success lets the ladder try 150.
        #expect(rig.texts.allSatisfy { $0.characters <= ($0.state == .degraded ? 80 : 150) })
        #expect(rig.lostCounted <= 2000)
        // Pieces small enough to arrive whole are kept and counted as received.
        #expect(rig.receivedCounted > 0)
        #expect(rig.cloudAudioSeconds > 0)
        await rig.expectInvariants()
        report("responses cut after 50 KB, cold start, 1 h", rig.summary)
    }
}

@Suite struct IntermittentLinkScenarios {
    /// PLAN 12: "20 s up / 40 s down for an hour". The path stays "satisfied" throughout.
    @Test func twentySecondsUpFortyDownForAnHour() async {
        var link = LinkScript()
        link.works = { $0 < warmUp || ($0 - warmUp).truncatingRemainder(dividingBy: 60) < 20 }
        let rig = ListeningRig(link: link)
        await rig.run(until: warmUp + 3600)

        let lost = rig.lost(from: warmUp, to: warmUp + 3600)
        let audio = rig.cloudAudio(from: warmUp, to: warmUp + 3600)
        report("20 s up / 40 s down, 1 h, 1.0x", "\(rig.summary(from: warmUp, to: warmUp + 3600)); "
            + "received \(rig.receivedCounted) in all; on-device voice \(rig.localVoiceSeconds) s; underruns \(rig.underruns.count); "
            + "largest loss \(rig.losses.map(\.counted).max() ?? 0); state at the end \(String(describing: rig.state))")
        // Set figures (PLAN 12): the losses stay under the careful threshold of rule 6, and
        // the cloud delivers at least 95% of the hour of audio the listener hears.
        #expect(lost <= RetryDefaults.carefulAboveLostCounted)
        #expect(audio >= 0.95 * 3600)
        #expect(rig.localVoiceSeconds == 0)
        #expect(rig.underruns.isEmpty)
        await rig.expectInvariants()
    }

    /// PLAN 12: "Wi-Fi/cellular flapping". Both networks work; the primary interface
    /// changes every 45 s and the old one is gone from the path.
    @Test func wifiAndCellularFlapEveryFortyFiveSeconds() async {
        var link = LinkScript()
        link.path = { time in
            guard time >= warmUp else { return .rigWifi }
            return Int((time - warmUp) / 45) % 2 == 0 ? .rigCellular : .rigWifi
        }
        let rig = ListeningRig(link: link)
        await rig.run(until: warmUp + 3600)

        let lost = rig.lost(from: warmUp, to: warmUp + 3600)
        let audio = rig.cloudAudio(from: warmUp, to: warmUp + 3600)
        report("Wi-Fi/cellular flap every 45 s, 1 h, 1.0x", "\(rig.summary(from: warmUp, to: warmUp + 3600)); "
            + "on-device voice \(rig.localVoiceSeconds) s; underruns \(rig.underruns.count); "
            + "largest loss \(rig.losses.map(\.counted).max() ?? 0); state at the end \(String(describing: rig.state))")
        // Set figures: the losses stay under the strict threshold of rule 6, and the cloud
        // delivers at least 95% of the hour of audio the listener hears.
        #expect(lost <= RetryDefaults.strictAboveLostCounted)
        #expect(audio >= 0.95 * 3600)
        #expect(rig.localVoiceSeconds == 0)
        #expect(rig.underruns.isEmpty)
        await rig.expectInvariants()
    }
}

@Suite struct SeekScenarios {
    /// PLAN 12: "20 seeks 3 s apart ... buy ≤ 4,000 counted characters and never empty the
    /// limiter", on a healthy link, and the cloud voice is still there for the last seek.
    @Test(arguments: [1.0, 2.0, 3.0])
    func twentySeeksThreeSecondsApart(speed: Double) async {
        var options = ListeningRig.Options()
        options.speed = speed
        options.step = 0.05
        let rig = ListeningRig(options: options)
        let firstSeek: TimeInterval = 20
        for index in 0..<20 {
            rig.at(firstSeek + 3 * TimeInterval(index)) { $0.seek(to: 200 + 60 * index) }
        }
        let lastSeek = firstSeek + 3 * 19
        let lastTarget = 200 + 60 * 19
        await rig.run(until: lastSeek + 3)

        let bought = rig.texts(from: firstSeek, to: lastSeek + 3)
        let counted = bought.reduce(0) { $0 + $1.counted }
        #expect(counted <= 4000)
        // Never empty: no playback request was ever held for a slot in the window.
        #expect(rig.windowRefusals.isEmpty)
        #expect(rig.leastLimiterRoom >= 1)
        #expect(rig.lostCounted == 0)
        #expect(rig.state == .healthy)

        // The cloud voice is there for the last seek: its audio arrives within the 4 s the
        // seek spacing allows at worst plus the latency of a first piece, and playback goes
        // on with it. (In this run the last seek falls on the worst phase of the spacing, so
        // with the default 4 s wait the on-device voice speaks the first sentence.)
        await rig.run(until: lastSeek + 60)
        let arrival = (rig.arrivalTimes[lastTarget] ?? .infinity) - lastSeek
        let firstPieceLatency = rig.latency.expectedFinish(characters: rig.planner.policy.firstPieceCharacters * 3 / 2)
        #expect(arrival <= SeekBuyingDefaults.rapidSeekStartSpacingSeconds + firstPieceLatency)
        #expect(rig.mode == .cloud)
        #expect(rig.playhead > lastTarget)
        #expect(rig.underruns.isEmpty)
        #expect(rig.localVoiceSeconds <= 45 * 0.2 / speed)   // one sentence at most
        #expect(rig.windowRefusals.isEmpty)
        #expect(rig.leastLimiterRoom >= 1)
        await rig.expectInvariants()
        report("20 seeks 3 s apart, \(speed)x", "bought \(counted) counted in \(bought.count) requests (until 3 s after the last seek); "
            + "checks \(rig.checks(from: firstSeek, to: lastSeek + 3)); cloud audio for the last seek after \(arrival) s; "
            + "on-device voice \(rig.localVoiceSeconds) s; least limiter room \(rig.leastLimiterRoom); "
            + "busiest minute \(rig.mostStartsInAnyMinute); bought in the minute after \(rig.texts(from: lastSeek + 3, to: lastSeek + 60).reduce(0) { $0 + $1.counted })")
    }
}

@Suite struct ReturnToCloudScenarios {
    /// Seconds from "the internet works" to the first sentence spoken by the cloud voice
    /// again, over a sweep of the moment the internet returns.
    static func returnTimes(
        pathEvent: Bool, returns: [TimeInterval], connectRetryOffsets: [TimeInterval] = [1, 3, 7]
    ) async -> (times: [TimeInterval], localVoiceStartedBy: TimeInterval, textsBefore: Int, checksBefore: Int) {
        var times: [TimeInterval] = []
        var latestLocalStart: TimeInterval = 0
        var textsBefore = 0
        var checksBefore = 0
        for back in returns {
            var link = LinkScript()
            link.works = { $0 >= back }
            if pathEvent { link.path = { $0 >= back ? .rigWifi : .none } }
            var options = ListeningRig.Options()
            options.sentenceCount = 400
            options.connectRetryOffsets = connectRetryOffsets
            let rig = ListeningRig(options: options, link: link)
            await rig.run(until: back + 60)
            times.append((rig.returnsToCloud.first ?? .infinity) - back)
            latestLocalStart = max(latestLocalStart, rig.localVoiceStarts.first ?? .infinity)
            textsBefore += rig.texts(from: 0, to: back).count
            checksBefore += rig.checks(from: 0, to: back)
            // The piece that brings the cloud voice back is a rule-3 piece.
            #expect((rig.texts.first?.characters ?? .max) <= 80)
            #expect(rig.lostCounted == 0)
            await rig.expectInvariants()
        }
        return (times, latestLocalStart, textsBefore, checksBefore)
    }

    /// PLAN 6.7 "Returning to the cloud voice while the local voice plays", with a path
    /// event: the listener pressed play with no path, the on-device voice took over after
    /// the 4 s wait, then the path appears.
    @Test func afterAPathEventTheCloudVoiceIsBackWithinFifteenSeconds() async {
        let returns = Array(stride(from: 20.0, through: 44, by: 0.75))
        let result = await Self.returnTimes(pathEvent: true, returns: returns)
        #expect(result.localVoiceStartedBy <= 5)
        #expect(result.textsBefore == 0)
        #expect(result.checksBefore == 0)                  // no path: not even a check
        #expect((result.times.max() ?? .infinity) <= 15)
        report("return to the cloud voice after a path event (\(returns.count) return times)",
               "min \(result.times.min() ?? -1) s, mean \(result.times.reduce(0, +) / Double(result.times.count)) s, max \(result.times.max() ?? -1) s")
    }

    /// The same without any event: the path says "satisfied" all along and the internet
    /// simply starts to work, somewhere in the first 30 s of the failed-check schedule
    /// (checks 5 s apart). Only a check can find out.
    @Test func withNoEventTheCloudVoiceIsBackWithinTwentySeconds() async {
        let returns = Array(stride(from: 6.0, through: 30, by: 0.75))
        let result = await Self.returnTimes(pathEvent: false, returns: returns)
        #expect(result.textsBefore == 0)                   // free checks only while it was dead
        #expect((result.times.max() ?? .infinity) <= 20)
        report("return to the cloud voice with no event, internet back within 30 s (\(returns.count) return times)",
               "min \(result.times.min() ?? -1) s, mean \(result.times.reduce(0, +) / Double(result.times.count)) s, max \(result.times.max() ?? -1) s; "
                + "checks while dead \(result.checksBefore) over all runs")

        // If a connection attempt begun on the dead link can never succeed, each failed
        // check costs its whole 8 s connect timeout and the figure is larger.
        let harsh = await Self.returnTimes(pathEvent: false, returns: returns, connectRetryOffsets: [])
        report("the same, when an attempt begun on the dead link always fails",
               "min \(harsh.times.min() ?? -1) s, mean \(harsh.times.reduce(0, +) / Double(harsh.times.count)) s, max \(harsh.times.max() ?? -1) s")
        #expect((harsh.times.max() ?? .infinity) <= 30)
    }
}
