import CoreModel
import Foundation
import Testing
@testable import TTSControl

// PLAN.md §6.7 (draft 6), rules 1 to 6, one suite per rule. Times are on the harness clock.

private let needy: [(AudioDemand, TextPurpose)] = [
    (AudioDemand(isPlaying: true, bufferedSeconds: 30), .playback),
    (AudioDemand(isPlaying: true, bufferedSeconds: 400), .playback),
    (AudioDemand(isPlaying: true, bufferedSeconds: 5), .interactive),
    (AudioDemand(isPlaying: true, localVoiceActive: true, bufferedSeconds: 0), .playback),
    (AudioDemand(isPlaying: false, isWaitingForNetwork: true, bufferedSeconds: 0), .playback),
    (AudioDemand(isPlaying: false, bufferedSeconds: 0, hasUnfinishedBufferingJob: true), .buffering),
    (AudioDemand(isPlaying: true, bufferedSeconds: 30, hasUnfinishedBufferingJob: true), .buffering),
]

// MARK: - Rule 1

@Suite struct Rule1NoInternetNoRequests {
    @Test func withNoPathNothingIsSentNothingIsCheckedAndThereIsNoWakeTime() {
        let h = GateHarness(configs: ["a", "b"])
        h.warmUp("a")
        h.gate.pathChanged(to: .none, now: h.now)
        #expect(h.gate.isOffline)
        // Offline is global to all configs.
        #expect(h.state("a") == .offline && h.state("b") == .offline)
        for second in 0..<600 {
            h.advance(1)
            // Triggers that are not the user's change nothing either.
            if second % 50 == 0 { h.gate.foreground(now: h.now) }
            if second % 70 == 0 { h.gate.resumedFromSuspension(now: h.now) }
            for (demand, purpose) in needy {
                h.demand = demand
                for config in ["a", "b"] {
                    #expect(h.action(config, purpose) == .sendNothing(.offline, wakeAt: nil))
                }
            }
        }
        #expect(h.check("a") == false)
        #expect(h.begin("a") == nil)
    }

    @Test func aResponseStillDeliveringIsLeftAloneWhileOffline() throws {
        let h = GateHarness()
        h.warmUp()
        h.advance(to: 1)
        let started = try #require(h.begin())
        h.advance(to: 2)
        let watched = h.gate.pathChanged(to: .none, now: h.now)
        #expect(watched == [started.token])
        h.gate.noteBytesReceived(started.token, now: h.now)
        // It keeps receiving: never aborted.
        #expect(h.gate.cancellationAdvice(for: started.token, now: h.now) == .recheck(at: 5))
        h.advance(to: 4)
        let settlement = try #require(h.finish(started.token, .complete()))
        #expect(settlement.usage == RequestUsage(reserved: 720, received: 720, lost: 0))
        #expect(h.state() == .offline)
    }

    @Test func aPathAfterOfflineLeadsToDegradedAndToACheckNeverToText() throws {
        let h = GateHarness()
        h.warmUp()
        h.advance(to: 10)
        h.gate.pathChanged(to: .none, now: h.now)
        h.advance(to: 30)
        h.gate.pathChanged(to: .wifi, now: h.now)
        #expect(h.state() == .degraded)
        #expect(h.action().checkPermit != nil)
        #expect(h.begin() == nil)
        #expect(h.check())
        // Then one small piece (rule 3).
        #expect(try #require(h.action().textPermit).maxCharacters == 80)
    }

    @Test func anOfflineSpellUnderFiveSecondsRestoresTheStateAndSizeAfterOnePassedCheck() throws {
        let h = GateHarness()
        h.warmUp()
        h.advance(to: 10)
        h.gate.pathChanged(to: .none, now: h.now)
        h.advance(to: 14.75)
        h.gate.pathChanged(to: .wifi, now: h.now)
        #expect(h.state() == .healthy)
        // ... but only after one passed check.
        #expect(h.begin() == nil)
        #expect(h.action().checkPermit != nil)
        #expect(h.check())
        #expect(try #require(h.action().textPermit).maxCharacters == 700)

        // The size ladder position survives as well.
        let climbing = GateHarness()
        climbing.startDegraded()
        #expect(climbing.send() == 80)
        #expect(climbing.send() == 150)
        climbing.gate.pathChanged(to: .none, now: climbing.now)
        climbing.advance(2)
        climbing.gate.pathChanged(to: .wifi, now: climbing.now)
        #expect(climbing.state() == .recovering)
        #expect(climbing.send() == 300)

        // If that one check fails, it is `degraded` after all.
        let unlucky = GateHarness()
        unlucky.warmUp()
        unlucky.gate.pathChanged(to: .none, now: 1)
        unlucky.advance(to: 3)
        unlucky.gate.pathChanged(to: .wifi, now: 3)
        unlucky.check("a", .noAnswer)
        #expect(unlucky.state() == .degraded)
    }

    @Test func aLongerSpellOrAFailedRequestInItIsNotRestored() throws {
        let other = HostKey("eastasia.tts.speech.microsoft.com")
        func spell(seconds: TimeInterval, failRequest: Bool) throws -> GateHarness {
            let h = GateHarness()
            h.gate.register("b", host: other)
            h.warmUp("a")
            h.warmUp("b")
            h.advance(to: 9)
            let started = try #require(h.begin("a"))
            h.advance(to: 10)
            h.gate.pathChanged(to: .none, now: h.now)
            h.advance(1)
            h.finish(started.token, failRequest ? .neverSent(.noPath) : .complete())
            h.advance(to: 10 + seconds)
            h.gate.pathChanged(to: .wifi, now: h.now)
            return h
        }
        #expect(try spell(seconds: 3, failRequest: false).state("b") == .healthy)
        #expect(try spell(seconds: 3, failRequest: true).state("b") == .degraded)
        #expect(try spell(seconds: 5, failRequest: false).state("b") == .degraded)
    }

    @Test func beforeTheFirstPathReportACheckComesFirst() throws {
        let h = GateHarness(path: nil)
        #expect(h.gate.path == .unknown)
        #expect(!h.gate.isOffline)
        #expect(h.begin() == nil)
        #expect(h.action().checkPermit != nil)
        #expect(h.check())
        #expect(h.begin() != nil)
    }

    /// `.requiresConnection` maps to `.available`: a connection attempt is what brings it up.
    @Test func onlyAnUnsatisfiedPathIsOffline() {
        let h = GateHarness(path: nil)
        h.gate.pathChanged(to: .available(NetworkIdentity(primary: NetworkInterface(kind: .other, name: "utun2"))), now: 0)
        #expect(!h.gate.isOffline)
        #expect(h.action().checkPermit != nil)
    }

    @Test(arguments: [true, false])
    func aStaleNoPathReportIsClearedByAPlaybackCommandOrARetryTap(retryTap: Bool) throws {
        let h = GateHarness()
        h.warmUp()
        h.advance(to: 10)
        h.gate.pathChanged(to: .none, now: h.now)
        h.advance(to: 100)
        #expect(h.action() == .sendNothing(.offline, wakeAt: nil))

        if retryTap { h.gate.userRetry(now: h.now) } else { h.gate.playbackCommand(now: h.now) }
        // Exactly one check is forced, although the report says "no path".
        let permit = try #require(h.action().checkPermit)
        #expect(permit.isForced)
        let token = try #require(h.beginCheck(permit))
        #expect(h.action() == .sendNothing(.offline, wakeAt: nil))
        h.advance(0.25)
        #expect(h.finishCheck(token, .ok) == .passed(roundTripSeconds: 0.085))

        // The report was stale: no longer offline, and the piece follows at once.
        #expect(!h.gate.isOffline)
        #expect(h.state() == .degraded)
        let text = try #require(h.action().textPermit)
        #expect(text.maxCharacters == 80)
        // The piece runs on the session the check proved.
        #expect(text.session == permit.session)
        // The monitor's next report is believed again.
        h.gate.pathChanged(to: .wifi, now: h.now)
        #expect(!h.gate.isOffline)
        h.gate.pathChanged(to: .none, now: h.now)
        #expect(h.gate.isOffline)
    }

    /// The play command re-creates the path monitor, which reports `.unknown` and then no
    /// path again: the check the command forces is still owed.
    @Test func theForcedCheckSurvivesTheMonitorItsPlayCommandReCreates() throws {
        let h = GateHarness()
        h.warmUp()
        h.gate.pathChanged(to: .none, now: 1)
        h.advance(to: 60)
        h.gate.playbackCommand(now: h.now)
        h.gate.pathChanged(to: .unknown, now: h.now)
        h.advance(0.1)
        h.gate.pathChanged(to: .none, now: h.now)
        #expect(h.gate.isOffline)
        let permit = try #require(h.action().checkPermit)
        #expect(permit.isForced)
        #expect(h.beginCheck(permit) != nil)
        // One check only.
        #expect(h.action() == .sendNothing(.offline, wakeAt: nil))
    }

    @Test func aForcedCheckThatFailsLeavesEverythingOfflineWithNoTimer() throws {
        let h = GateHarness()
        h.warmUp()
        h.gate.pathChanged(to: .none, now: 1)
        h.advance(to: 60)
        h.gate.playbackCommand(now: h.now)
        #expect(h.check("a", .noAnswer))
        #expect(h.gate.isOffline)
        for _ in 0..<300 {
            h.advance(1)
            #expect(h.action() == .sendNothing(.offline, wakeAt: nil))
        }
        #expect(h.checkTimes == [0, 60])
    }

    @Test func simulatorBuildsTreatNoPathAsDegraded() {
        let h = GateHarness { $0.treatNoPathAsDegraded = true }
        h.warmUp()
        h.advance(to: 20)
        h.gate.pathChanged(to: .none, now: h.now)
        #expect(!h.gate.isOffline)
        #expect(h.state() == .degraded)
        #expect(h.action().checkPermit != nil)
    }

    @Test func anIdenticalPathReportChangesNothing() {
        let h = GateHarness()
        h.warmUp()
        let before = h.gate
        #expect(h.pathChanged(.wifi).isEmpty)
        #expect(h.gate == before)
    }
}

// MARK: - Rule 2

@Suite struct Rule2CheckBeforeText {
    static let transportFailures: [TextResult] = [
        .possiblySent(), .dropped(deliveredCharacters: 60),
        .neverSent(.noPath), .neverSent(.dns), .neverSent(.connection), .neverSent(.tls), .notFullySent,
    ]

    @Test(arguments: transportFailures)
    func inDegradedNoTextIsSentUntilACheckPasses(failure: TextResult) throws {
        let h = GateHarness()
        h.warmUp()
        let started = try #require(h.begin())
        h.finish(started.token, failure)
        #expect(h.state() == .degraded)
        for _ in 0..<200 {
            h.advance(1)
            #expect(h.action().textPermit == nil)
            h.check("a", .noAnswer)
            #expect(h.begin() == nil)
        }
        h.gate.foreground(now: h.now)
        #expect(h.check())
        #expect(try #require(h.begin()).permit.maxCharacters <= 80)
        #expect(h.textTimes.count == 3)
    }

    @Test func inHealthyACheckIsRequiredWhenNoByteArrivedForTenSeconds() throws {
        let h = GateHarness()
        h.warmUp()   // a byte at t = 0
        h.advance(to: 10)
        let permit = try #require(h.action().textPermit)
        #expect(permit.expiresAt == 10)
        h.advance(to: 10.25)
        #expect(h.action().checkPermit != nil)
        #expect(h.begin() == nil)
        #expect(h.check())
        let afterCheck = try #require(h.action().textPermit)
        #expect(afterCheck.maxCharacters == 700 && afterCheck.expiresAt == 15.25)

        // Bytes of a running response keep the host proven.
        let running = try #require(h.begin())
        h.advance(to: 24)
        h.gate.noteBytesReceived(running.token, now: h.now)
        h.advance(to: 33)
        #expect(h.action().textPermit != nil)
        h.advance(to: 34.5)
        #expect(h.action().checkPermit != nil)
    }

    @Test func aCheckIsOwedOnAColdStartAndAfterAResumeFromSuspension() {
        let h = GateHarness()
        #expect(h.state() == .healthy)
        #expect(h.action().checkPermit != nil)
        h.warmUp()
        #expect(h.action().textPermit != nil)
        h.gate.resumedFromSuspension(now: h.now)
        #expect(h.state() == .healthy)
        #expect(h.action().checkPermit != nil)   // although a byte arrived this very second
    }

    @Test func aPassedCheckIsValidForFiveSecondsAndThePieceCanGoAtOnce() throws {
        let h = GateHarness()
        h.startDegraded()   // now = 5
        #expect(h.check())
        let permit = try #require(h.action().textPermit)   // at once, same instant
        #expect(permit.expiresAt == 10)
        h.advance(to: 10)
        #expect(h.action().textPermit != nil)
        h.advance(to: 10.25)
        #expect(h.action().checkPermit != nil)
        // The old permit is refused after its time.
        #expect(h.beginText(permit, characters: 80, counted: 100) == nil)
    }

    @Test func theChecksAnswerIsNeverAVerdictOnTheKeyOrTheConfig() {
        for status in [401, 403, 404] {
            let h = GateHarness()
            h.check("a", .answered(status: status, roundTripSeconds: 0.085))
            #expect(h.state() == .healthy)
            #expect(h.gate.health(for: "a")?.state == .healthy)
            #expect(h.action().textPermit != nil)
        }
        // A 429 or no answer is a failed check, and nothing more.
        for failure in [CheckResult.answered(status: 429, roundTripSeconds: 0.1), .noAnswer] {
            let h = GateHarness()   // a config that has never succeeded
            h.check("a", failure)
            #expect(h.state() == .degraded)
            #expect(h.gate.health(for: "a")?.state == .healthy)
        }
        // So is a certificate failure on a config that has worked before (captive portal,
        // interception, wrong clock). On one that never has it is the config's error:
        // `ConfigErrorFindings` in RetryReviewFindingTests.swift.
        let worked = GateHarness()
        worked.warmUp()
        worked.advance(60)
        worked.check("a", .certificateFailure)
        #expect(worked.state() == .degraded)
        #expect(worked.gate.health(for: "a")?.state == .healthy)
        // A 5xx leads to serverTrouble.
        let h = GateHarness()
        h.check("a", .answered(status: 503, roundTripSeconds: 0.1))
        #expect(h.state() == .serverTrouble)
    }

    @Test func aFailedCheckRecordsNoLossAndCostsNoSlot() throws {
        let h = GateHarness()
        h.warmUp()
        h.advance(to: 20)
        let startsBefore = h.limiter.usage().startsInWindow
        #expect(h.check("a", .noAnswer))
        #expect(h.state() == .degraded)
        #expect(h.gate.lostInWindow(now: h.now) == 0)
        #expect(h.gate.governor.mode(now: h.now) == .normal)
        #expect(h.limiter.usage().startsInWindow == startsBefore)
        // No gap of rule 4 either: the next passed check is followed by the piece.
        h.advance(5)
        #expect(h.check())
        #expect(h.begin() != nil)
    }

    /// Every 5 s for 30 s, every 10 s until 2 min, every 30 s until 10 min, then every 60 s.
    @Test func failedCheckRetriesFollowTheDecaySchedule() {
        let h = GateHarness()
        for second in 0...840 {
            h.advance(to: TimeInterval(second))
            if !h.check("a", .noAnswer) {
                #expect(h.action().hold == .waitingForCheck)
                #expect(h.action().wakeAt.map { $0 > h.now } == true)
            }
        }
        let expected: [TimeInterval] = [0, 5, 10, 15, 20, 25, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120]
            + stride(from: 150, through: 600, by: 30).map { TimeInterval($0) } + [660, 720, 780, 840]
        #expect(h.checkTimes == expected)
        #expect(h.textTimes.isEmpty)
    }

    @Test func withMoreBufferedAndForJobsChecksAreFurtherApart() {
        func firstChecks(_ demand: AudioDemand, _ purpose: TextPurpose) -> [TimeInterval] {
            let h = GateHarness()
            h.demand = demand
            h.purpose = purpose
            for second in 0...130 {
                h.advance(to: TimeInterval(second))
                h.check("a", .noAnswer)
            }
            return h.checkTimes
        }
        #expect(firstChecks(AudioDemand(isPlaying: true, bufferedSeconds: 120), .playback)
            == [0, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120])
        #expect(firstChecks(AudioDemand(isPlaying: true, bufferedSeconds: 500), .playback) == [0, 30, 60, 90, 120])
        // A buffering job with nothing playing: 30 s, then 60 s.
        #expect(firstChecks(AudioDemand(isPlaying: false, bufferedSeconds: 0, hasUnfinishedBufferingJob: true), .buffering)
            == [0, 30, 60, 90, 120])
    }

    @Test func checksRunOnlyWhileAudioIsNeeded() {
        let h = GateHarness()
        h.startDegraded()
        #expect(h.action().checkPermit != nil)
        // Never while paused by the user or with the buffer at its target.
        for idle in [AudioDemand.paused, AudioDemand(isPlaying: true, bufferedSeconds: 600, bufferAtTarget: true)] {
            h.demand = idle
            for step in 0..<100 {
                #expect(h.action() == .sendNothing(.notNeeded, wakeAt: nil))
                h.clock.advance(by: TimeInterval(step))
            }
        }
        // "Waiting for network" is not a user pause.
        h.demand = AudioDemand(isPlaying: false, isWaitingForNetwork: true, bufferedSeconds: 0)
        #expect(h.action().checkPermit != nil)
        // An unfinished buffering job keeps checks alive for its own requests.
        h.demand = AudioDemand(isPlaying: false, bufferedSeconds: 0, hasUnfinishedBufferingJob: true)
        #expect(h.action("a", .playback) == .sendNothing(.notNeeded, wakeAt: nil))
        #expect(h.action("a", .buffering).checkPermit != nil)
    }

    enum Trigger: CaseIterable {
        case pathChange, foreground, playbackCommand, successOnTheSameHost, retryTap

        func fire(_ h: GateHarness) {
            switch self {
            case .pathChange: h.gate.pathChanged(to: .cellular, now: h.now)
            case .foreground: h.gate.foreground(now: h.now)
            case .playbackCommand: h.gate.playbackCommand(now: h.now)
            case .successOnTheSameHost: h.gate.hostAnswered(GateHarness.host, now: h.now)
            case .retryTap: h.gate.userRetry(now: h.now)
            }
        }
    }

    @Test(arguments: Trigger.allCases)
    func aTriggerStartsACheckAtOnceAndNeverATextRequest(trigger: Trigger) {
        let h = GateHarness()
        h.check("a", .noAnswer)
        h.advance(to: 1)
        #expect(h.action() == .sendNothing(.waitingForCheck, wakeAt: 5))
        trigger.fire(h)
        #expect(h.action().checkPermit != nil)
        #expect(h.begin() == nil)
        // The trigger restarts the sequence: 5 s again after the next failure.
        h.check("a", .noAnswer)
        #expect(h.action() == .sendNothing(.waitingForCheck, wakeAt: 6))
    }

    @Test func onlyOneCheckRunsAtATime() throws {
        let h = GateHarness()
        let permit = try #require(h.action().checkPermit)
        let token = try #require(h.beginCheck(permit))
        #expect(h.action() == .sendNothing(.checkInFlight, wakeAt: nil))
        #expect(h.beginCheck(permit) == nil)
        #expect(h.finishCheck(token, .ok) != nil)
        #expect(h.finishCheck(token, .ok) == nil)   // reported once
    }

    /// A check passes at t while rule 4's gate is closed until t + 40 s: no further check
    /// runs, exactly one is scheduled for the moment the gate opens, and the piece follows.
    @Test func whileAGateIsClosedChecksStopAndExactlyOneRunsWhenItOpens() throws {
        let h = GateHarness { $0.lossGapLadder = [40] }
        h.userSize = 80
        h.warmUp()                                  // t = 0: check, piece, healthy
        h.advance(to: 1)
        let running = try #require(h.begin())       // a second request, bytes still fresh
        h.advance(to: 11.5)
        let permit = try #require(h.action().checkPermit)   // pre-flight for the next one
        let check = try #require(h.beginCheck(permit))
        h.advance(to: 12)
        h.finish(running.token, .possiblySent())    // a loss at the smallest size: gap until 52
        #expect(h.finishCheck(check, .ok) == .passed(roundTripSeconds: 0.085))

        var time = 12.0
        while time < 52 {
            h.advance(to: time)
            #expect(h.action() == .sendNothing(.lossBackoff, wakeAt: 52))
            // Triggers that grant no early attempt do not start a check either.
            h.gate.hostAnswered(GateHarness.host, now: h.now)
            #expect(h.check() == false)
            time += 0.5
        }
        h.advance(to: 52)
        #expect(h.check())
        let piece = try #require(h.begin())
        // The lost response delivered nothing: one sentence (rule 3).
        #expect(piece.permit.maxCharacters == 1)
        #expect(piece.permit.planningCaps.lastDeliveredCharacters == 0)
        #expect(h.checkTimes == [0, 52])
        #expect(h.textTimes == [0, 1, 52])
    }

    @Test func aSlowCheckStartsTheNextTextAtTheSmallPieceLadder() throws {
        // Over 500 ms.
        let h = GateHarness()
        h.check("a", .answered(status: 401, roundTripSeconds: 0.6))
        #expect(h.state() == .recovering)
        #expect(try #require(h.action().textPermit).maxCharacters == 80)
        #expect(h.send() == 80)
        #expect(h.send() == 150)

        // Over three times the running median.
        func sizeAfterFourthCheck(roundTrip: TimeInterval) throws -> Int {
            let h = GateHarness()
            h.warmUp()
            for _ in 0..<2 {
                h.advance(11)
                h.check()
            }
            h.advance(11)
            h.check("a", .answered(status: 401, roundTripSeconds: roundTrip))
            return try #require(h.action().textPermit).maxCharacters
        }
        #expect(try sizeAfterFourthCheck(roundTrip: 0.2) == 700)
        #expect(try sizeAfterFourthCheck(roundTrip: 0.3) == 80)
    }

    /// The caller retires its URLSession whenever the generation changes: on entering
    /// degraded, on leaving offline and on a new network. The check and the text request
    /// after it carry the same generation; a failed check does not change it.
    @Test func theSessionGenerationSaysWhenToUseAFreshSession() throws {
        let h = GateHarness()
        let first = try #require(h.action().checkPermit).session
        h.warmUp()
        let lost = try #require(h.begin())
        #expect(lost.permit.session == first)
        h.finish(lost.token, .possiblySent())

        let afterLoss = try #require(h.action().checkPermit).session
        #expect(afterLoss > first)
        h.check("a", .noAnswer)
        h.advance(5)
        #expect(try #require(h.action().checkPermit).session == afterLoss)
        h.check()
        #expect(try #require(h.action().textPermit).session == afterLoss)

        h.gate.pathChanged(to: .none, now: h.now)
        h.advance(20)
        h.gate.pathChanged(to: .wifi, now: h.now)
        let afterOffline = try #require(h.action().checkPermit).session
        #expect(afterOffline > afterLoss)

        for path in [NetworkPath.cellular, .wifi, .otherWifi, .wifiWithVPN] {
            let before = try #require(h.action().checkPermit).session
            h.gate.pathChanged(to: path, now: h.now)
            #expect(try #require(h.action().checkPermit).session > before)
        }
    }

    @Test func aNewNetworkWhileHealthyOwesACheck() throws {
        let h = GateHarness()
        h.warmUp()
        #expect(h.action().textPermit != nil)
        h.gate.pathChanged(to: .cellular, now: h.now)
        #expect(h.state() == .healthy)
        #expect(h.action().checkPermit != nil)
        #expect(h.check())
        #expect(try #require(h.action().textPermit).maxCharacters == 700)
    }

    @Test func aStaleOrReusedPermitIsRefused() throws {
        let h = GateHarness()
        // Check permits.
        let checkPermit = try #require(h.action().checkPermit)
        h.gate.foreground(now: h.now)   // something changed
        #expect(h.beginCheck(checkPermit) == nil)
        h.warmUp()

        // Text permits.
        let stale = try #require(h.action().textPermit)
        h.gate.hostAnswered(GateHarness.host, now: h.now)
        #expect(h.beginText(stale, characters: 700, counted: 720) == nil)
        let fresh = try #require(h.action().textPermit)
        #expect(h.beginText(fresh, characters: 700, counted: 720) != nil)
        #expect(h.beginText(fresh, characters: 700, counted: 720) == nil)
    }

    @Test func askingIsPure() {
        let h = GateHarness(configs: ["a", "b"])
        h.warmUp()
        h.advance(to: 30)
        let before = h.gate
        let first = h.action()
        for _ in 0..<50 {
            for (demand, purpose) in needy {
                h.demand = demand
                _ = h.action("a", purpose)
                _ = h.action("b", purpose)
            }
        }
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 30)
        #expect(h.gate == before)
        #expect(h.action() == first)
    }
}

// MARK: - Rule 3

@Suite struct Rule3FirstTextIsSmall {
    @Test func theFirstTextAfterTroubleIsOnePieceOfAtMostEightyCharacters() throws {
        let h = GateHarness()
        h.startDegraded()
        h.check()
        #expect(try #require(h.action().textPermit).maxCharacters == 80)

        let small = GateHarness()
        small.userSize = 60
        small.startDegraded()
        small.check()
        #expect(try #require(small.action().textPermit).maxCharacters == 60)
    }

    @Test func itIsNoLargerThanWhatTheLastResponseDelivered() throws {
        let h = GateHarness()
        h.warmUp()
        let started = try #require(h.begin())
        let settlement = try #require(h.finish(started.token, .dropped(deliveredCharacters: 38)))
        // Counted in full and lost in full: nothing of a broken transfer is kept (decision 81).
        #expect(settlement.usage == RequestUsage(reserved: 720, received: 0, lost: 720))
        #expect(settlement.followUp == .requestAgainThroughGate)
        h.check()
        #expect(try #require(h.action().textPermit).maxCharacters == 38)
        #expect(h.send() == 38)
        // A piece that small says nothing about 80 characters: the ladder starts there.
        #expect(h.send() == 80)
        #expect(h.send() == 150)
    }

    @Test func exactlyOneRequestIsInFlightInEveryStateExceptHealthy() throws {
        let h = GateHarness()
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 5)   // far below low water
        h.startDegraded()
        h.check()
        let first = try #require(h.begin())            // degraded
        #expect(h.action() == .sendNothing(.textInFlight, wakeAt: nil))
        #expect(h.action("a", .interactive) == .sendNothing(.textInFlight, wakeAt: nil))
        h.finish(first.token, .complete())
        #expect(h.state() == .recovering)
        let second = try #require(h.begin())           // recovering
        #expect(h.action() == .sendNothing(.textInFlight, wakeAt: nil))
        h.finish(second.token, .http(503))
        #expect(h.state() == .serverTrouble)
        h.advance(15)
        h.check()
        let third = try #require(h.begin())            // serverTrouble
        #expect(h.action() == .sendNothing(.textInFlight, wakeAt: nil))
        h.finish(third.token, .complete())

        // In healthy the limiter's numbers apply (§6.3), not the gate's.
        let healthy = GateHarness()
        healthy.warmUp()
        #expect(healthy.begin() != nil)
        #expect(healthy.begin() != nil)
        #expect(healthy.begin("a", .interactive) != nil)
        #expect(healthy.gate.textsInFlight.count == 3)
    }

    @Test func recoveringIsEnteredByTheFirstSuccessfulTextNeverByACheck() {
        let h = GateHarness()
        h.startDegraded()
        #expect(h.check())
        #expect(h.state() == .degraded)
        #expect(h.send() == 80)
        #expect(h.state() == .recovering)
    }

    @Test(arguments: [(1000, [80, 150, 300, 600, 1000]), (700, [80, 150, 300, 600, 700]), (200, [80, 150, 200]), (80, [80, 80])])
    func theLadderClimbsOnCleanSuccessesUpToTheUsersSize(userSize: Int, sizes: [Int]) {
        let h = GateHarness()
        h.userSize = userSize
        h.startDegraded()
        var sent: [Int] = []
        for _ in sizes {
            #expect(h.state() != .healthy)
            sent.append(h.send() ?? -1)
        }
        #expect(sent == sizes)
        // A clean success at the user's size ends the recovery.
        #expect(h.state() == .healthy)
        #expect(h.send() == userSize)
    }

    @Test func outsideHealthyEveryTextRequestFollowsAPassedCheck() {
        let h = GateHarness()
        h.startDegraded()
        for _ in 0..<5 {
            h.advance(6)   // the previous check has expired
            #expect(h.action().checkPermit != nil)
            #expect(h.send() != nil)
        }
        #expect(h.checkTimes.count == 1 + 5)
        #expect(h.textTimes.count == 5)
    }

    /// "Clean" = complete and delivered faster than playback.
    @Test func aResponseSlowerThanPlaybackDoesNotClimbTheLadder() {
        let h = GateHarness()
        h.startDegraded()
        #expect(h.send("a", .complete(fasterThanPlayback: false)) == 80)
        #expect(h.state() == .recovering)
        #expect(h.send("a", .complete(fasterThanPlayback: false)) == 80)
        #expect(h.send() == 80)
        #expect(h.send("a", .complete(fasterThanPlayback: false)) == 150)
        #expect(h.send() == 150)
        #expect(h.send() == 300)
    }

    @Test func aLossDropsBackToEightyAndToDegraded() throws {
        let h = GateHarness()
        h.startDegraded()
        #expect(h.send() == 80)
        #expect(h.send() == 150)
        #expect(h.send("a", .possiblySent()) == 300)
        #expect(h.state() == .degraded)
        // Nothing came back: one sentence first, then the 80.
        #expect(h.send() == 1)
        #expect(h.send() == 80)
        // A response that was cut after 80 characters or more leaves the 80 at once.
        #expect(h.send("a", .dropped(deliveredCharacters: 120)) == 150)
        #expect(h.state() == .degraded)
        #expect(h.send() == 80)
    }
}

// MARK: - Rule 4

@Suite struct Rule4CeilingAndGap {
    @Test func afterALossTheCeilingIsHalfTheLostSizeAndRisesAStepPerThreeCleanSuccesses() throws {
        let h = GateHarness()
        h.warmUp()
        #expect(h.send("a", .possiblySent()) == 700)
        var sizes: [Int] = []
        for _ in 0..<11 { sizes.append(h.send() ?? -1) }
        // One sentence (nothing came back), the ladder to the ceiling, three at it, a step.
        #expect(sizes == [1, 80, 150, 300, 350, 350, 350, 600, 600, 600, 700])
        #expect(h.state() == .healthy)
    }

    @Test func theCeilingLastsTenMinutes() {
        let h = GateHarness()
        h.warmUp()
        h.send("a", .possiblySent())
        #expect(h.send() == 1)
        #expect(h.send() == 80)
        #expect(h.send() == 150)
        #expect(h.send() == 300)
        #expect(h.send() == 350)
        h.advance(600)
        // The ceiling is gone; the ladder goes on from the rung above what was proven.
        #expect(h.send() == 600)
        #expect(h.send() == 700)
        #expect(h.state() == .healthy)
    }

    @Test func theCeilingIsNeverUnderEighty() {
        let h = GateHarness()
        h.userSize = 100
        h.warmUp()
        #expect(h.send("a", .possiblySent()) == 100)
        var sizes: [Int] = []
        for _ in 0..<5 { sizes.append(h.send() ?? -1) }
        #expect(sizes == [1, 80, 80, 80, 100])
        #expect(RetryDefaults.sizeCeiling(afterLosing: 700) == 350)
        #expect(RetryDefaults.sizeCeiling(afterLosing: 100) == 80)
    }

    /// The check passes but the audio does not arrive: 15, 60, 300, 900, then 1,800 s.
    @Test func consecutiveLossesAtTheSmallestSizeWaitLongerEachTime() {
        let h = GateHarness()
        h.startDegraded()
        #expect(h.loseSmallPieces(7) == [15, 60, 300, 900, 1800, 1800, 1800])
        // Seven requests of 200 counted characters in a little over two hours.
        #expect(h.textTimes.count == 7)
        #expect(h.now == 5 + 15 + 60 + 300 + 900 + 1800 + 1800)
    }

    @Test func aLossAboveTheSmallestSizeOpensNoGapButTheNextPieceIsSmall() throws {
        let h = GateHarness()
        h.warmUp()
        #expect(h.send("a", .possiblySent()) == 700)
        #expect(h.action().checkPermit != nil)   // at once: no wait
        h.check()
        // Small: one sentence, since nothing of the lost response came back.
        let next = try #require(h.action().textPermit)
        #expect(next.maxCharacters == 1)
        #expect(next.planningCaps.lastDeliveredCharacters == 0)
    }

    @Test func theGapStepsBackOneLevelPerCleanSuccess() {
        let h = GateHarness()
        h.startDegraded()
        #expect(h.loseSmallPieces(3) == [15, 60, 300])
        h.advance(300)
        // One sentence first (the lost responses delivered nothing). Clean, it opens the
        // gap, but it is no proof of 80 characters and steps nothing back.
        #expect(h.send() == 1)
        #expect(h.action().hold != .lossBackoff)
        #expect(h.send() == 80)          // clean: one level back, no gap open
        #expect(h.action().hold != .lossBackoff)
        // The next loss at the smallest size waits 300 s again, not 900 and not 15.
        #expect(h.loseSmallPieces(1) == [300])
        // Two clean successes: two levels back.
        h.advance(300)
        #expect(h.send() == 1)
        #expect(h.send() == 80)
        #expect(h.send() == 80)
        #expect(h.loseSmallPieces(1) == [60])
    }

    @Test func nothingShortensTheGapAndNoCheckRunsInsideIt() {
        let h = GateHarness()
        h.startDegraded()
        #expect(h.loseSmallPieces(2) == [15, 60])
        let lostAt = h.now
        for _ in 0..<59 {
            h.advance(1)
            h.gate.hostAnswered(GateHarness.host, now: h.now)
            h.gate.resumedFromSuspension(now: h.now)
            #expect(h.action() == .sendNothing(.lossBackoff, wakeAt: lostAt + 60))
            #expect(h.check() == false)
        }
        h.advance(1)
        #expect(h.action().checkPermit != nil)
    }

    @Test func failuresThatSentNothingDoNotStepTheGapLadder() throws {
        let h = GateHarness()
        h.warmUp()   // a config that has worked: a TLS failure is network trouble
        h.advance(11)
        h.startDegraded()
        for failure in [TextResult.neverSent(.connection), .neverSent(.dns), .neverSent(.noPath), .notFullySent, .neverSent(.tls)] {
            for _ in 0..<3 {
                h.gate.hostAnswered(GateHarness.host, now: h.now)   // a trigger: check at once
                #expect(h.check())
                let started = try #require(h.begin())
                let settlement = try #require(h.finish(started.token, failure))
                #expect(settlement.usage.lost == 0 && settlement.usage.received == 0)
                #expect(settlement.refundLimiterSlot == (failure != .notFullySent))
                // No gap of rule 4; the next check simply follows the failed-check schedule.
                #expect(h.action() == .sendNothing(.waitingForCheck, wakeAt: h.now + 5))
                h.advance(1)
            }
        }
        #expect(h.gate.lostInWindow(now: h.now) == 0)
        h.gate.hostAnswered(GateHarness.host, now: h.now)
        #expect(h.loseSmallPieces(1) == [15])
    }

    enum EarlyEvent: CaseIterable {
        case offlineThenPath, networkChange, playbackCommand, retryTap, foreground

        func fire(_ h: GateHarness, round: Int) {
            switch self {
            case .offlineThenPath:
                h.gate.pathChanged(to: .none, now: h.now)
                h.gate.pathChanged(to: .wifi, now: h.now)
            case .networkChange:
                h.gate.pathChanged(to: [NetworkPath.cellular, .otherWifi, .wifiWithVPN][round % 3], now: h.now)
            case .playbackCommand: h.gate.playbackCommand(now: h.now)
            case .retryTap: h.gate.userRetry(now: h.now)
            case .foreground: h.gate.foreground(now: h.now)
            }
        }
    }

    /// One early attempt, at most once per 60 s; the ladder position is kept.
    @Test(arguments: EarlyEvent.allCases)
    func theListedEventsGrantOneEarlyAttemptPerSixtySeconds(event: EarlyEvent) throws {
        let h = GateHarness()
        h.startDegraded()
        #expect(h.loseSmallPieces(3) == [15, 60, 300])
        let thirdLoss = h.now
        h.advance(10)
        #expect(h.action() == .sendNothing(.lossBackoff, wakeAt: thirdLoss + 300))

        event.fire(h, round: 0)
        // A check first, never text; then the one small piece.
        #expect(h.action().checkPermit != nil)
        #expect(h.check())
        let attempt = try #require(h.begin())
        #expect(attempt.permit.maxCharacters == 1)   // one sentence: nothing came back before
        h.finish(attempt.token, .possiblySent())
        // "The ladder position is kept": the lost early attempt is not a fourth step. The
        // 300 s of the level the link is at start again from this loss.
        let attemptLost = h.now
        #expect(h.action() == .sendNothing(.lossBackoff, wakeAt: attemptLost + 300))

        // Within 60 s of the last early attempt nothing is granted.
        h.advance(59)
        event.fire(h, round: 1)
        #expect(h.action() == .sendNothing(.lossBackoff, wakeAt: attemptLost + 300))
        #expect(h.check() == false)
        h.advance(1)
        event.fire(h, round: 2)
        #expect(h.action().checkPermit != nil)
    }

    @Test func anEarlyAttemptIsOneAttempt() throws {
        let h = GateHarness()
        h.startDegraded()
        #expect(h.loseSmallPieces(2) == [15, 60])
        let wake = h.now + 60
        h.advance(5)
        h.gate.foreground(now: h.now)
        #expect(h.send("a", .http(503)) == 1)    // used, answered, nothing lost
        h.advance(to: wake - 1)
        #expect(h.action().hold == .lossBackoff)   // the gap is back in force
    }

    /// Three consecutive checks faster than twice the healthy median also grant it. Checks
    /// stop while the gap is open, so through the gate this can only follow checks that run
    /// for another reason; the rule itself is pinned here on the link state.
    @Test func threeFastChecksGrantAnEarlyAttemptOnTheLinkState() {
        var link = HostLink()
        link.stepLossLadder(now: 0, ladder: RetryDefaults.lossGapLadder)
        link.stepLossLadder(now: 0, ladder: RetryDefaults.lossGapLadder)
        #expect(link.lossGateUntil == 60 && link.lossLevel == 2)
        link.grantEarlyAttempt(now: 10, spacing: 60)
        #expect(link.earlyAttemptCredit && link.lossLevel == 2)
        link.earlyAttemptCredit = false
        link.grantEarlyAttempt(now: 50, spacing: 60)
        #expect(!link.earlyAttemptCredit)
        // With no gap open there is nothing to grant.
        var open = HostLink()
        open.grantEarlyAttempt(now: 10, spacing: 60)
        #expect(!open.earlyAttemptCredit && open.lastEarlyAttemptAt == nil)
        #expect(RetryDefaults.fastChecksForEarlyAttempt == 3 && RetryDefaults.fastCheckMedianFactor == 2)
    }

    @Test func aRequestCanceledBecauseItsNetworkWentAwayCountsForRule6ButNotAsAConsecutiveLoss() throws {
        func afterLoss(networkWentAway: Bool) throws -> GateHarness {
            let h = GateHarness()
            h.userSize = 80
            h.warmUp()
            let started = try #require(h.begin())
            h.gate.pathChanged(to: .cellular, now: h.now)
            h.advance(3)
            h.finish(started.token, .possiblySent(canceledBecauseNetworkWentAway: networkWentAway))
            return h
        }
        let canceled = try afterLoss(networkWentAway: true)
        #expect(canceled.gate.lostInWindow(now: canceled.now) == 100)
        #expect(canceled.action().checkPermit != nil)   // no gap
        let plain = try afterLoss(networkWentAway: false)
        #expect(plain.gate.lostInWindow(now: plain.now) == 100)
        #expect(plain.action() == .sendNothing(.lossBackoff, wakeAt: plain.now + 15))
    }
}

// MARK: - Rule 5

@Suite struct Rule5RunningRequests {
    @Test func afterAPathChangeOnlyASilentRequestWhoseInterfaceIsGoneMayBeCanceled() throws {
        let h = GateHarness()
        h.warmUp()
        h.advance(to: 1)
        let started = try #require(h.begin())
        h.advance(to: 2)
        h.gate.noteBytesReceived(started.token, now: h.now)
        h.advance(to: 3)
        #expect(h.pathChanged(.cellular) == [started.token])
        #expect(h.gate.cancellationAdvice(for: started.token, now: h.now) == .recheck(at: 5))
        h.advance(to: 4.5)
        h.gate.noteBytesReceived(started.token, now: h.now)    // still delivering: never aborted
        h.advance(to: 5)
        #expect(h.gate.cancellationAdvice(for: started.token, now: h.now) == .recheck(at: 7.5))
        h.advance(to: 7.5)
        #expect(h.gate.cancellationAdvice(for: started.token, now: h.now) == .mayCancel)

        // The old interface is still part of the path: left to the idle timeout.
        let wifi = NetworkInterface(kind: .wifi, name: "en0")
        let cell = NetworkInterface(kind: .cellular, name: "pdp_ip0")
        h.gate.pathChanged(to: .available(NetworkIdentity(primary: cell), interfaces: [cell, wifi]), now: h.now)
        h.advance(100)
        #expect(h.gate.cancellationAdvice(for: started.token, now: h.now) == .leaveRunning)

        h.finish(started.token, .complete())
        #expect(h.gate.cancellationAdvice(for: started.token, now: h.now) == .leaveRunning)
    }

    @Test func aPathUpdateThatLeavesThePrimaryInterfaceUnchangedCancelsNothingAndOwesNoCheck() throws {
        let h = GateHarness()
        h.warmUp()
        let started = try #require(h.begin())
        let wifi = NetworkInterface(kind: .wifi, name: "en0")
        let cell = NetworkInterface(kind: .cellular, name: "pdp_ip0")
        // Cellular joined as a second interface.
        h.gate.pathChanged(to: .available(NetworkIdentity(primary: wifi, networkToken: "home"), interfaces: [wifi, cell]), now: h.now)
        h.advance(8)
        #expect(h.gate.cancellationAdvice(for: started.token, now: h.now) == .leaveRunning)
        #expect(h.action().textPermit != nil)
    }
}

// MARK: - Rule 6 through the gate

@Suite struct Rule6ThroughTheGate {
    @Test func carefulModeCapsPiecesAt150AndPausesBuffering() throws {
        let h = GateHarness()
        h.warmUp()
        h.gate.restoreLosses([LossAge(secondsAgo: 400, counted: 1501)], now: h.now)
        #expect(h.gate.governor.mode(now: h.now) == .careful)
        #expect(try #require(h.action().textPermit).maxCharacters == 150)
        // One request in flight while the governor is not normal.
        #expect(h.begin() != nil)
        #expect(h.action() == .sendNothing(.textInFlight, wakeAt: nil))
        // Far-ahead buffering and buffering jobs are paused. The wake time is when the
        // mode ends by the rolling hour: the loss is 400 s old.
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 30, hasUnfinishedBufferingJob: true)
        #expect(h.action("a", .buffering) == .sendNothing(.downloadsPaused, wakeAt: h.now + 3200))
    }

    @Test func strictModeCapsPiecesAtEightyAndWaitsFiveMinutesAfterALoss() throws {
        let h = GateHarness()
        h.warmUp()
        h.gate.restoreLosses([LossAge(secondsAgo: 10, counted: 3001)], now: h.now)
        #expect(h.gate.governor.mode(now: h.now) == .strict)
        #expect(h.action() == .sendNothing(.governor, wakeAt: 290))
        h.advance(to: 289)
        #expect(h.check() == false)   // no check while the gate is closed
        h.advance(to: 290)
        #expect(h.check())
        #expect(try #require(h.action().textPermit).maxCharacters == 80)

        // A loss starts the five minutes again (the longer of the two gaps applies).
        #expect(h.send("a", .possiblySent()) == 80)
        #expect(h.action() == .sendNothing(.governor, wakeAt: 590))
    }

    /// Gaps attach to losses only, a mode ends after three clean successes in a row and
    /// 30 s without a loss, and sizes then resume from the ceiling, not the user's size.
    @Test func theGovernorNeverHoldsBackALinkThatHasBecomeClean() {
        let h = GateHarness()
        h.warmUp()
        h.gate.restoreLosses([LossAge(secondsAgo: 10, counted: 3001)], now: h.now)
        h.advance(to: 290)
        // Size-capped pieces go back to back: no gap follows a clean success.
        #expect(h.send() == 80)
        #expect(h.action().textPermit != nil)
        #expect(h.send() == 80)
        #expect(h.send() == 80)
        #expect(h.now == 290)
        // Three in a row, but not yet 30 s of clean flow: still strict, still flowing.
        #expect(h.gate.governor.mode(now: h.now) == .strict)
        h.advance(to: 319)
        #expect(h.send() == 80)
        #expect(h.gate.governor.mode(now: h.now) == .strict)
        h.advance(to: 320)
        #expect(h.send() == 80)
        #expect(h.gate.governor.mode(now: h.now) == .normal)
        #expect(h.gate.lostInWindow(now: h.now) == 3001)   // the hour is still over the threshold

        var sizes: [Int] = []
        for _ in 0..<13 { sizes.append(h.send() ?? -1) }
        #expect(sizes == [80, 80, 80, 150, 150, 150, 300, 300, 300, 600, 600, 600, 700])
        #expect(h.state() == .healthy)
        #expect(h.now == 320)
        // The next loss trips it again at once.
        h.send("a", .possiblySent())
        #expect(h.gate.governor.mode(now: h.now) == .strict)
    }

    @Test func theGovernorCountsLossesOfTheWholeDevice() throws {
        let h = GateHarness()
        h.userSize = 1000
        h.gate.register("b", host: HostKey("eastasia.tts.speech.microsoft.com"))
        h.warmUp("a")
        h.warmUp("b")
        h.gate.restoreLosses([LossAge(secondsAgo: 1800, counted: 500)], now: h.now)
        #expect(h.send("a", .possiblySent()) == 1000)   // 1,020 more on host a
        #expect(h.gate.lostInWindow(now: h.now) == 1520)
        #expect(h.state("b") == .healthy)
        #expect(try #require(h.action("b").textPermit).maxCharacters == 150)
    }

    /// Rule 6 pauses buffering jobs in careful mode, also with nothing playing (rewritten:
    /// the job used to go on, one size-capped request at a time). It is not deadlocked:
    /// the mode ends when its losses leave the rolling hour, the hold carries that time,
    /// and the job then goes on at the user's size.
    @Test func aBufferingJobWithNothingPlayingIsNotDeadlockedByTheGovernor() {
        let h = GateHarness()
        h.demand = AudioDemand(isPlaying: false, bufferedSeconds: 0, hasUnfinishedBufferingJob: true)
        h.purpose = .buffering
        h.warmUp()
        h.gate.restoreLosses([LossAge(secondsAgo: 400, counted: 1501)], now: h.now)
        #expect(h.gate.governor.mode(now: h.now) == .careful)
        let ends = h.now + 3200
        #expect(h.action() == .sendNothing(.downloadsPaused, wakeAt: ends))
        #expect(h.send() == nil)
        h.advance(to: ends - 1)
        #expect(h.action() == .sendNothing(.downloadsPaused, wakeAt: ends))
        h.advance(to: ends)
        #expect(h.gate.governor.mode(now: h.now) == .normal)
        #expect(h.action().hold != .downloadsPaused)
        #expect(h.send() == 700)
    }
}

/// design-2 §2.6 F2: opening a book runs the keyless check the next Play would owe, so the
/// connection is warm. The check's validity is unchanged.
@Suite struct PrepareToPlayRunsTheOwedCheck {
    /// Nothing plays: the reader shows a book.
    static let idle = AudioDemand(isPlaying: false, bufferedSeconds: 0, bufferAtTarget: true)

    @Test func aColdStartChecksAtOnceAndNothingElse() throws {
        let h = GateHarness()
        h.demand = Self.idle
        // Without the prepare, nothing runs while nothing is needed.
        #expect(h.action().hold == .notNeeded)
        let permit = try #require(h.gate.prepareToPlay(for: "a", now: h.now))
        #expect(!permit.isForced)
        // Pure: asking again changes nothing.
        #expect(h.gate.prepareToPlay(for: "a", now: h.now) == permit)
        let token = try #require(h.beginCheck(permit))
        #expect(h.gate.prepareToPlay(for: "a", now: h.now) == nil)   // a check is in flight
        h.finishCheck(token, .ok)

        // A Play within 5 s sends text with no second check.
        h.advance(4)
        #expect(h.gate.prepareToPlay(for: "a", now: h.now) == nil)
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 0)
        #expect(h.action().textPermit != nil)
    }

    @Test func theValidityIsUnchanged() throws {
        let h = GateHarness()
        h.demand = Self.idle
        let permit = try #require(h.gate.prepareToPlay(for: "a", now: h.now))
        let token = try #require(h.beginCheck(permit))
        h.finishCheck(token, .ok)
        // A Play 20 s later checks again, on the warm connection.
        h.advance(20)
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 0)
        #expect(h.action().checkPermit != nil)
        #expect(h.gate.prepareToPlay(for: "a", now: h.now) != nil)
    }

    @Test func nothingWhenNoCheckIsOwed() {
        let h = GateHarness()
        h.warmUp()
        // A byte arrived just now: the link is proven for 10 s.
        #expect(h.gate.prepareToPlay(for: "a", now: h.now) == nil)
        h.advance(11)
        #expect(h.gate.prepareToPlay(for: "a", now: h.now) != nil)
    }

    @Test func nothingWhileOfflineAndNoForcedCheck() {
        let h = GateHarness(path: NetworkPath.none)
        #expect(h.gate.prepareToPlay(for: "a", now: h.now) == nil)
        h.pathChanged(.wifi)
        #expect(h.gate.prepareToPlay(for: "a", now: h.now) != nil)
    }

    @Test func nothingForAnUnknownOrDisabledConfig() {
        let h = GateHarness()
        #expect(h.gate.prepareToPlay(for: "missing", now: h.now) == nil)
        h.gate.setEnabled(false, for: "a")
        #expect(h.gate.prepareToPlay(for: "a", now: h.now) == nil)
    }

    /// A rejected key waits for the user: opening a book sends nothing.
    @Test func nothingForAConfigThatWaitsForTheUser() {
        let h = GateHarness()
        h.warmUp()
        h.advance(1)
        h.send("a", .http(401))
        #expect(h.state() == .authFailed)
        h.advance(30)
        #expect(h.gate.prepareToPlay(for: "a", now: h.now) == nil)
    }

    /// A failed check is not repeated sooner than the relaxed schedule allows.
    @Test func aFailedCheckWaitsForItsRetryTime() throws {
        let h = GateHarness()
        h.demand = Self.idle
        let permit = try #require(h.gate.prepareToPlay(for: "a", now: h.now))
        let token = try #require(h.beginCheck(permit))
        h.finishCheck(token, .noAnswer)
        #expect(h.state() == .degraded)
        h.advance(5)
        #expect(h.gate.prepareToPlay(for: "a", now: h.now) == nil)
        h.advance(25)
        #expect(h.gate.prepareToPlay(for: "a", now: h.now) != nil)
    }
}
