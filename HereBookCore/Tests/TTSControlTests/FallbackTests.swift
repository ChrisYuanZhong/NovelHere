import CoreModel
import Foundation
import Testing
@testable import TTSControl

private typealias Entry = OnlineFallbackSelector.Entry<String>
private typealias Selection = OnlineFallbackSelector.Selection<String>

// An entry holds only the config-owned health. There is no value of it that stands for
// network trouble, so the list cannot be walked for that reason (PLAN 5.4).
private let healthy = ProviderHealth()
/// Wait until t = 200.
private let rateLimited = ProviderHealth().rateLimited(at: 0, retryAfter: 200)
private let quotaExhausted = ProviderHealth().quotaExhausted(at: 0)
private let authFailed = ProviderHealth().unauthorized(at: 0)
private let misconfigured = ProviderHealth().misconfigured(at: 0)

private func select(_ configs: [Entry], current: String?, now: TimeInterval = 10, buffered: TimeInterval = 600) -> Selection {
    OnlineFallbackSelector.select(configs: configs, current: current, now: now, bufferedSeconds: buffered)
}

@Suite struct OnlineFallbackSelectorTests {
    @Test func startsWithTheFirstEnabledConfig() {
        let configs = [Entry(id: "a", isEnabled: false, health: healthy), Entry(id: "b", health: healthy), Entry(id: "c", health: healthy)]
        #expect(select(configs, current: nil) == .use("b"))
        #expect(select(configs, current: "gone") == .use("b"))
        #expect(select(configs, current: "a") == .use("b"))   // the current one was disabled
    }

    @Test func primaryRateLimitedWithHealthySecondaryMovesDownOnlyIfTheBufferWillNotLast() {
        let configs = [Entry(id: "a", health: rateLimited), Entry(id: "b", health: healthy)]
        #expect(select(configs, current: "a", now: 10, buffered: 600) == .use("a"))   // the buffer covers the wait
        #expect(select(configs, current: "a", now: 10, buffered: 190) == .use("a"))
        #expect(select(configs, current: "a", now: 10, buffered: 189) == .use("b"))
        #expect(select(configs, current: "a", now: 10, buffered: 0) == .use("b"))
    }

    /// Network trouble never walks the list: whatever a text request or a check ran into in
    /// transport, the selection built from the gate stays where it is, with any buffer.
    @Test(arguments: Rule2CheckBeforeText.transportFailures + [.http(503)])
    func networkTroubleWithThreeConfigsStaysOnThePrimary(failure: TextResult) throws {
        let h = GateHarness(configs: ["a", "b", "c"])
        h.warmUp("a")
        let started = try #require(h.begin("a"))
        h.finish(started.token, failure)
        h.advance(30)
        h.check("a", .noAnswer)
        #expect(h.state("a") != .healthy)
        #expect(h.gate.health(for: "a")?.state == .healthy)
        for buffered: TimeInterval in [600, 30, 0] {
            #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: buffered) == .use("a"))
        }
        // The same holds further down the list, and with no path at all.
        #expect(h.gate.selection(current: "b", now: h.now, bufferedSeconds: 0) == .use("a"))   // "a" is not out: back up
        h.gate.pathChanged(to: .none, now: h.now)
        #expect(h.state("a") == .offline)
        #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: 0) == .use("a"))
    }

    @Test func configOwnedFailuresMoveDownWhateverTheBuffer() {
        for broken in [quotaExhausted, authFailed, misconfigured] {
            let configs = [Entry(id: "a", health: broken), Entry(id: "b", health: healthy)]
            #expect(select(configs, current: "a", buffered: 3600) == .use("b"))
        }
    }

    @Test func movesDownPastEntriesThatAreDisabledOrOutThemselves() {
        let configs = [
            Entry(id: "a", health: quotaExhausted),
            Entry(id: "b", isEnabled: false, health: healthy),
            Entry(id: "c", health: authFailed),
            Entry(id: "d", health: healthy),
        ]
        #expect(select(configs, current: "a") == .use("d"))
    }

    @Test func recoveryMovesBackUp() {
        var configs = [Entry(id: "a", health: quotaExhausted), Entry(id: "b", health: healthy), Entry(id: "c", health: healthy)]
        #expect(select(configs, current: "b") == .use("b"))
        configs[0].health.recordSuccess(now: 300)   // the probe was answered
        #expect(select(configs, current: "b", now: 300) == .use("a"))
        #expect(select(configs, current: "c", now: 300) == .use("a"))   // straight to the highest answering one
    }

    @Test func doesNotMoveBackUpBeforeTheHigherConfigAnswers() {
        // The secondary has refilled the buffer, so the primary's wait no longer outlasts
        // it; the primary is still rate-limited and has not answered a probe.
        let configs = [Entry(id: "a", health: rateLimited), Entry(id: "b", health: healthy)]
        #expect(select(configs, current: "b", now: 100, buffered: 600) == .use("b"))
        #expect(select(configs, current: "b", now: 250, buffered: 600) == .use("b"))   // wait over, still no answer
    }

    @Test func aDisabledHigherConfigIsNeverChosen() {
        let configs = [Entry(id: "a", isEnabled: false, health: healthy), Entry(id: "b", health: healthy)]
        #expect(select(configs, current: "b") == .use("b"))
    }

    @Test func noneUsableWhenEveryEnabledConfigIsOutForItsOwnReason() {
        let configs = [Entry(id: "a", health: quotaExhausted), Entry(id: "b", health: authFailed), Entry(id: "c", isEnabled: false, health: healthy)]
        #expect(select(configs, current: "a") == .noneUsable)
        #expect(select(configs, current: "b") == .noneUsable)
        #expect(select(configs, current: nil) == .noneUsable)
        #expect(select([], current: nil) == .noneUsable)
        // Rate-limited past the buffer, nothing else: none usable until the wait ends.
        #expect(select([Entry(id: "a", health: rateLimited)], current: "a", now: 10, buffered: 20) == .noneUsable)
        #expect(select([Entry(id: "a", health: rateLimited)], current: "a", now: 200, buffered: 0) == .use("a"))
    }

    @Test func networkTroubleIsNeverNoneUsable() {
        let h = GateHarness(configs: ["a", "b"])
        h.check("a", .noAnswer)
        #expect(h.state("a") == .degraded && h.state("b") == .degraded)
        #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: 0) == .use("a"))
        h.gate.pathChanged(to: .none, now: h.now)
        #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: 0) == .use("a"))
        #expect(h.gate.selection(current: nil, now: h.now, bufferedSeconds: 0) == .use("a"))
    }

    @Test func withNothingBelowItFallsBackToAnEarlierConfigThatIsStillWaiting() {
        // The primary is rate-limited but the buffer now covers its wait; the secondary's key was rejected.
        let configs = [Entry(id: "a", health: rateLimited), Entry(id: "b", health: authFailed)]
        #expect(select(configs, current: "b", now: 10, buffered: 600) == .use("a"))
        #expect(select(configs, current: "b", now: 10, buffered: 20) == .noneUsable)
    }

    /// While a lower config plays because a higher one is only rate-limited, it buys at most
    /// ~2 minutes ahead in pieces of at most 300 characters.
    @Test func aLowerConfigBuysLittleWhileAHigherOneIsOnlyRateLimited() {
        let cap = LowerConfigBuyCap()
        #expect(cap.aheadSeconds == 120 && cap.maxPieceCharacters == 300)
        let limited = [Entry(id: "a", health: rateLimited), Entry(id: "b", health: healthy), Entry(id: "c", health: healthy)]
        #expect(OnlineFallbackSelector.buyCap(configs: limited, current: "b") == cap)
        #expect(OnlineFallbackSelector.buyCap(configs: limited, current: "c") == cap)
        #expect(OnlineFallbackSelector.buyCap(configs: limited, current: "a") == nil)
        #expect(OnlineFallbackSelector.buyCap(configs: limited, current: "gone") == nil)
        // Quota, key and config trouble do not end soon: the lower config buys normally.
        for broken in [quotaExhausted, authFailed, misconfigured, healthy] {
            let configs = [Entry(id: "a", health: broken), Entry(id: "b", health: healthy)]
            #expect(OnlineFallbackSelector.buyCap(configs: configs, current: "b") == nil)
        }
        // A disabled higher config does not count.
        let disabled = [Entry(id: "a", isEnabled: false, health: rateLimited), Entry(id: "b", health: healthy)]
        #expect(OnlineFallbackSelector.buyCap(configs: disabled, current: "b") == nil)
    }
}

@Suite struct LocalFallbackPolicyTests {
    @Test func graceOptionsMatchTheSetting() {
        #expect(LocalVoiceGrace.allCases.map(\.seconds) == [0, 4, 10, 30, 60, 180, 300, nil])
        #expect(LocalVoiceGrace.default == .seconds4)
    }

    /// The setting is stored by these names: a stored choice keeps its meaning whatever
    /// the cases are called in code.
    @Test func graceOptionsAreStoredByStableNames() throws {
        #expect(LocalVoiceGrace.allCases.map(\.rawValue)
            == ["immediately", "seconds4", "seconds10", "seconds30", "minute1", "minutes3", "minutes5", "never"])
        let encoded = try JSONEncoder().encode(LocalVoiceGrace.allCases)
        #expect(String(decoding: encoded, as: UTF8.self)
            == #"["immediately","seconds4","seconds10","seconds30","minute1","minutes3","minutes5","never"]"#)
        #expect(try JSONDecoder().decode([LocalVoiceGrace].self, from: encoded) == LocalVoiceGrace.allCases)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(LocalVoiceGrace.self, from: Data(#""seconds5""#.utf8)) }
    }

    private func decide(
        _ grace: LocalVoiceGrace, stalledFor stalled: TimeInterval, inBackground: Bool = false, buffered: TimeInterval = 0,
        cloudCanPlay: Bool = true
    ) -> LocalFallbackPolicy.Decision {
        LocalFallbackPolicy.decision(
            bufferedSeconds: buffered, stalledFor: stalled, graceSetting: grace, cloudCanPlay: cloudCanPlay,
            isInBackground: inBackground)
    }

    /// Decision 84: when the cloud can't play, nothing is waited for: the on-device voice at
    /// once, whatever the wait, in the foreground and the background; with audio buffered it
    /// plays first.
    @Test(arguments: LocalVoiceGrace.allCases.filter { $0 != .never })
    func whenTheCloudCannotPlayTheOnDeviceVoiceReadsAtOnce(grace: LocalVoiceGrace) {
        for background in [false, true] {
            #expect(decide(grace, stalledFor: 0, inBackground: background, cloudCanPlay: false) == .useLocalVoice)
            #expect(decide(grace, stalledFor: 0, inBackground: background, buffered: 0.5, cloudCanPlay: false)
                == .playBuffered)
        }
    }

    /// "Never Use On-Device Voice" stays never when the cloud can't play: the wait of
    /// "never", the background's pause path after a minute included.
    @Test func neverWaitsEvenWhenTheCloudCannotPlay() {
        #expect(decide(.never, stalledFor: 0, cloudCanPlay: false) == .wait(remaining: nil))
        #expect(decide(.never, stalledFor: 1_000, cloudCanPlay: false) == .wait(remaining: nil))
        #expect(decide(.never, stalledFor: 10, inBackground: true, cloudCanPlay: false) == .wait(remaining: 50))
        #expect(decide(.never, stalledFor: 60, inBackground: true, cloudCanPlay: false) == .runPausePath)
    }

    @Test func thePlaysWaitDefaultsToTenSeconds() {
        #expect(LocalVoiceGrace.playStartDefault == .seconds10)
        #expect(LocalVoiceGrace.playStartDefault.seconds == 10)
    }

    @Test func noLocalVoiceWhileCloudAudioIsBuffered() {
        for grace in LocalVoiceGrace.allCases {
            for background in [false, true] {
                #expect(decide(grace, stalledFor: 1000, inBackground: background, buffered: 0.5) == .playBuffered)
            }
        }
    }

    @Test func defaultWaitsFourSecondsThenUsesTheLocalVoice() {
        for background in [false, true] {
            #expect(decide(.default, stalledFor: 0, inBackground: background) == .wait(remaining: 4))
            #expect(decide(.default, stalledFor: 3.5, inBackground: background) == .wait(remaining: 0.5))
            #expect(decide(.default, stalledFor: 4, inBackground: background) == .useLocalVoice)
            #expect(decide(.default, stalledFor: 500, inBackground: background) == .useLocalVoice)
        }
    }

    @Test func zeroGraceUsesTheLocalVoiceAtOnce() {
        #expect(decide(.immediately, stalledFor: 0) == .useLocalVoice)
        #expect(decide(.immediately, stalledFor: 0, inBackground: true) == .useLocalVoice)
    }

    @Test(arguments: [LocalVoiceGrace.seconds10, .seconds30, .minute1])
    func gracesUpToAMinuteEndInTheLocalVoice(grace: LocalVoiceGrace) {
        let seconds = grace.seconds!
        for background in [false, true] {
            #expect(decide(grace, stalledFor: seconds - 1, inBackground: background) == .wait(remaining: 1))
        }
        #expect(decide(grace, stalledFor: seconds) == .useLocalVoice)
        if seconds < 60 { #expect(decide(grace, stalledFor: seconds, inBackground: true) == .useLocalVoice) }
    }

    /// PLAN 6.7: in the background iOS keeps the app running only while it plays, so with
    /// "never" or a wait of a minute or more the pause path runs after 60 s of silence.
    @Test(arguments: [LocalVoiceGrace.minute1, .minutes3, .minutes5, .never])
    func inTheBackgroundThePausePathRunsAfterSixtySecondsOfSilence(grace: LocalVoiceGrace) {
        #expect(decide(grace, stalledFor: 10, inBackground: true) == .wait(remaining: 50))
        #expect(decide(grace, stalledFor: 59.5, inBackground: true) == .wait(remaining: 0.5))
        #expect(decide(grace, stalledFor: 60, inBackground: true) == .runPausePath)
        #expect(decide(grace, stalledFor: 170, inBackground: true) == .runPausePath)
        #expect(decide(grace, stalledFor: 1_000_000, inBackground: true) == .runPausePath)
    }

    /// The setting's text and PLAN 6.7 group a one-minute wait with the pause: at 60 s of
    /// silence in the background the pause path comes first, not the on-device voice.
    @Test func aOneMinuteWaitPausesInTheBackground() {
        #expect(decide(.minute1, stalledFor: 60, inBackground: true) == .runPausePath)
        #expect(decide(.minute1, stalledFor: 60) == .useLocalVoice)
        #expect(decide(.seconds30, stalledFor: 60, inBackground: true) == .useLocalVoice)
        #expect(decide(.never, stalledFor: 1_000_000, inBackground: true) == .runPausePath)
    }

    /// In the foreground the wait is not a pause: "3 minutes" and "5 minutes" reach the
    /// on-device voice, and "never" waits for cloud audio however long it takes.
    @Test func inTheForegroundTheWholeGraceIsWaited() {
        #expect(decide(.minutes3, stalledFor: 10) == .wait(remaining: 170))
        #expect(decide(.minutes3, stalledFor: 60) == .wait(remaining: 120))
        #expect(decide(.minutes3, stalledFor: 179) == .wait(remaining: 1))
        #expect(decide(.minutes3, stalledFor: 180) == .useLocalVoice)
        #expect(decide(.minutes5, stalledFor: 120) == .wait(remaining: 180))
        #expect(decide(.minutes5, stalledFor: 300) == .useLocalVoice)
        for stalled in [0.0, 59.5, 60, 1_000_000] {
            #expect(decide(.never, stalledFor: stalled) == .wait(remaining: nil))
        }
    }

    /// The local voice does not depend on why cloud audio is missing: the same decision
    /// whether the network is down or every config is out.
    @Test func theLocalVoiceIsNotAnEntryOfTheOnlineList() {
        let h = GateHarness(configs: ["a", "b"])
        h.check("a", .noAnswer)   // network down
        #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: 0) == .use("a"))
        let allOut = [Entry(id: "a", health: quotaExhausted)]
        #expect(select(allOut, current: "a", buffered: 0) == .noneUsable)
        #expect(decide(.default, stalledFor: 4) == .useLocalVoice)
    }
}

/// PLAN 6.7 rule 6 on the governor alone. `Rule6ThroughTheGate` covers its effect on permits.
@Suite struct WasteGovernorTests {
    @Test func thresholdsAreAbsoluteCountedCharactersPerRollingHour() {
        var governor = WasteGovernor()
        governor.recordLoss(counted: 1500, now: 0)
        #expect(governor.mode(now: 0) == .normal)          // not above 1,500
        governor.recordLoss(counted: 1, now: 1)
        #expect(governor.mode(now: 1) == .careful)
        governor.recordLoss(counted: 1499, now: 2)
        #expect(governor.mode(now: 2) == .careful)         // 3,000: not above
        governor.recordLoss(counted: 1, now: 3)
        #expect(governor.mode(now: 3) == .strict)
        #expect(governor.lostInWindow(now: 3) == 3001)
        #expect(WasteGovernor.Configuration().carefulAboveLostCounted == 1500)
        #expect(WasteGovernor.Configuration().strictAboveLostCounted == 3000)
    }

    /// One lost 1,000-character piece (1,020) is not enough; two are.
    @Test func modesInPieces() {
        var governor = WasteGovernor()
        governor.recordLoss(counted: counted(1000), now: 0)
        #expect(governor.mode(now: 0) == .normal)
        governor.recordLoss(counted: counted(1000), now: 1)
        #expect(governor.mode(now: 1) == .careful)
        governor.recordLoss(counted: counted(1000), now: 2)
        #expect(governor.mode(now: 2) == .strict)
    }

    @Test func carefulCapsAt150AndPausesBufferingWithNoGap() {
        var governor = WasteGovernor()
        governor.recordLoss(counted: 1501, now: 0)
        #expect(governor.maxPieceCharacters(700, now: 1) == 150)
        #expect(governor.maxPieceCharacters(80, now: 1) == 80)
        #expect(governor.mode(now: 1) == .careful)   // the gate pauses buffering outside normal
        #expect(governor.nextTextTime(now: 1) == nil)
    }

    @Test func strictCapsAtEightyAndWaitsFiveMinutesAfterEachLoss() {
        var governor = WasteGovernor()
        governor.recordLoss(counted: 3001, now: 100)
        #expect(governor.maxPieceCharacters(700, now: 101) == 80)
        #expect(governor.nextTextTime(now: 101) == 400)
        governor.recordLoss(counted: 100, now: 400)
        #expect(governor.nextTextTime(now: 401) == 700)
        #expect(governor.mode(now: 401) == .strict)
    }

    /// After a clean success the next size-capped piece may go at once.
    @Test func gapsAttachToLossesOnly() {
        var governor = WasteGovernor()
        governor.recordLoss(counted: 3001, now: 100)
        governor.recordCleanSuccess(now: 400)
        #expect(governor.mode(now: 400) == .strict)
        #expect(governor.nextTextTime(now: 400) == nil)
        #expect(governor.maxPieceCharacters(700, now: 400) == 80)
    }

    @Test func aModeEndsAfterThreeCleanSuccessesInARowAndThirtySecondsWithoutALoss() {
        // The 30 s are seconds of clean flow: from the first clean success after the loss.
        // (From the loss itself they would mean nothing after strict mode's 5-minute gap.)
        var governor = WasteGovernor()
        governor.recordLoss(counted: 3001, now: 0)
        #expect(governor.recordCleanSuccess(now: 300) == nil)
        #expect(governor.recordCleanSuccess(now: 301) == nil)
        #expect(governor.recordCleanSuccess(now: 302) == nil)       // three in a row, 2 s of clean flow
        #expect(governor.mode(now: 302) == .strict)
        #expect(governor.nextTextTime(now: 302) == nil)             // but nothing holds the next piece back
        #expect(governor.recordCleanSuccess(now: 329) == nil)
        #expect(governor.recordCleanSuccess(now: 330) == .strict)   // the mode that ended
        #expect(governor.mode(now: 330) == .normal)
        #expect(governor.maxPieceCharacters(700, now: 330) == 700)

        // Thirty clean seconds with fewer than three successes are not enough either.
        var careful = WasteGovernor()
        careful.recordLoss(counted: 1501, now: 0)
        #expect(careful.recordCleanSuccess(now: 5) == nil)
        #expect(careful.recordCleanSuccess(now: 40) == nil)
        #expect(careful.mode(now: 40) == .careful)
        #expect(careful.recordCleanSuccess(now: 41) == .careful)

        // A response slower than playback restarts the count of successes ...
        var interrupted = WasteGovernor()
        interrupted.recordLoss(counted: 1501, now: 0)
        interrupted.recordCleanSuccess(now: 40)
        interrupted.recordCleanSuccess(now: 41)
        interrupted.recordSlowSuccess()
        #expect(interrupted.recordCleanSuccess(now: 75) == nil)
        #expect(interrupted.recordCleanSuccess(now: 76) == nil)
        #expect(interrupted.recordCleanSuccess(now: 77) == .careful)

        // ... and a loss restarts both the count and the clean seconds.
        var lostAgain = WasteGovernor()
        lostAgain.recordLoss(counted: 1501, now: 0)
        lostAgain.recordCleanSuccess(now: 10)
        lostAgain.recordCleanSuccess(now: 20)
        lostAgain.recordLoss(counted: 5, now: 30)
        for time in [35.0, 45, 55, 64] { #expect(lostAgain.recordCleanSuccess(now: time) == nil) }
        #expect(lostAgain.recordCleanSuccess(now: 65) == .careful)
    }

    @Test func afterAModeEndedTheNextLossTripsItAtOnceWhileTheHourIsStillOver() {
        var governor = WasteGovernor()
        governor.recordLoss(counted: 3001, now: 0)
        for time in [300.0, 301, 330] { governor.recordCleanSuccess(now: time) }
        #expect(governor.mode(now: 330) == .normal)
        governor.recordLoss(counted: 100, now: 400)
        #expect(governor.mode(now: 400) == .strict)
        #expect(governor.nextTextTime(now: 400) == 700)
    }

    @Test func lossesLeaveTheHourAndTheModeWithThem() {
        var governor = WasteGovernor()
        governor.recordLoss(counted: 1750, now: 0)
        governor.recordLoss(counted: 1750, now: 1800)
        #expect(governor.mode(now: 1800) == .strict)
        #expect(governor.mode(now: 3599) == .strict)
        #expect(governor.mode(now: 3600) == .careful)   // the first loss is an hour old
        #expect(governor.lostInWindow(now: 3600) == 1750)
        #expect(governor.mode(now: 5400) == .normal)
        #expect(governor.nextTextTime(now: 5400) == nil)
    }

    /// The loss record survives restarts (PLAN 6.6): the governor is seeded from it.
    @Test func restoredFromThePersistedLossRecord() {
        var governor = WasteGovernor()
        governor.restore(losses: [(secondsAgo: 3000, counted: 1250), (secondsAgo: 60, counted: 2000), (secondsAgo: 4000, counted: 4500)], now: 10_000)
        #expect(governor.lostInWindow(now: 10_000) == 3250)   // the one older than an hour is ignored
        #expect(governor.mode(now: 10_000) == .strict)
        #expect(governor.nextTextTime(now: 10_000) == 10_240)   // five minutes after the loss of a minute ago
        #expect(governor.mode(now: 10_601) == .careful)
        // A wall clock that moved backward cannot make a loss disappear.
        var skewed = WasteGovernor()
        skewed.restore(losses: [(secondsAgo: -500, counted: 1501)], now: 50)
        #expect(skewed.mode(now: 50) == .careful)
    }

    @Test func noAllowanceIsInvolved() {
        // 1% of a 500,000 month used to be the threshold (5,000). It is 1,500 for every config (3,000 before decision 98).
        var governor = WasteGovernor()
        governor.recordLoss(counted: 1501, now: 0)
        #expect(governor.mode(now: 0) != .normal)
        #expect(ProviderLimitDefaults.monthlyAllowance == 500_000)
    }
}
