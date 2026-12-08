import CoreModel
import Foundation
import Testing
@testable import TTSControl

/// PLAN 6.7 "What an attempt costs": one test per row of the table.
@Suite struct AttemptClassification {
    private func outcome(
        _ code: Int?, started: Bool, bodySent: Bool, status: Int? = nil, bytes: Int = 0, canceled: Bool = false, invalid: Bool = false
    ) -> AttemptOutcome {
        AttemptClassifier.classify(AttemptReport(
            urlErrorCode: code, requestStarted: started, bodyFullySent: bodySent, httpStatus: status,
            bytesReceived: bytes, canceledByUs: canceled, audioIsInvalid: invalid))
    }

    @Test func neverSentByErrorCode() {
        let expected: [Int: NeverSentCause] = [
            -1009: .noPath, -1003: .dns, -1006: .dns,
            -1004: .connection, -1018: .connection, -1019: .connection, -1020: .connection,
            -1200: .connection, -1201: .tls, -1202: .tls, -1203: .tls, -1204: .tls, -1205: .tls, -1206: .tls,
            -1000: .policy, -1002: .policy, -1022: .policy,
        ]
        for (code, cause) in expected {
            #expect(outcome(code, started: false, bodySent: false) == .neverSent(cause))
            // These codes precede sending even if the metrics claim a request start.
            #expect(outcome(code, started: true, bodySent: false) == .neverSent(cause))
        }
    }

    /// The same code can mean opposite things: a timeout while connecting sent nothing.
    @Test func aTimeoutOrDropBeforeTheRequestStartedIsNeverSent() {
        #expect(outcome(-1001, started: false, bodySent: false) == .neverSent(.connection))
        #expect(outcome(-1005, started: false, bodySent: false) == .neverSent(.connection))
        #expect(outcome(-999, started: false, bodySent: false, canceled: true) == .neverSent(.canceled))
    }

    @Test func startedButBodyNotCompletelyWrittenIsNotFullySent() {
        #expect(outcome(-1005, started: true, bodySent: false) == .notFullySent)
        #expect(outcome(-1001, started: true, bodySent: false) == .notFullySent)
        #expect(outcome(-999, started: true, bodySent: false, canceled: true) == .notFullySent)
    }

    @Test(arguments: [-1001, -1005, -1011, -1017, -999])
    func bodyWrittenThenNoResponseIsPossiblySent(code: Int) {
        #expect(outcome(code, started: true, bodySent: true, canceled: code == -999) == .possiblySent)
    }

    /// The client cannot tell whether the server received a body it wrote, whatever the code.
    @Test func metricsWinOverTheCodeOnceTheBodyLeft() {
        #expect(outcome(-1009, started: true, bodySent: true) == .possiblySent)
        #expect(outcome(-1200, started: true, bodySent: true) == .possiblySent)
    }

    @Test(arguments: [400, 401, 403, 415, 429, 500, 502, 503, 404, 301])
    func aNon2xxStatusIsThatStatus(status: Int) {
        #expect(outcome(nil, started: true, bodySent: true, status: status) == .httpStatus(status))
        // Even if the connection then failed.
        #expect(outcome(-1005, started: true, bodySent: true, status: status) == .httpStatus(status))
    }

    @Test func a200ThatThenFailsIsStartedThenDropped() {
        #expect(outcome(-1005, started: true, bodySent: true, status: 200, bytes: 50_000) == .startedThenDropped)
        #expect(outcome(-1001, started: true, bodySent: true, status: 200, bytes: 0) == .startedThenDropped)
        #expect(outcome(-999, started: true, bodySent: true, status: 200, bytes: 9_000, canceled: true) == .startedThenDropped)
    }

    /// Decision 81: a 200 whose transfer ended clean is whole: `complete`, however short its
    /// audio, or `invalidAudio` when its bytes are not audio. A transfer that ended with an
    /// error is dropped whatever its bytes are.
    @Test func a200ThatEndedCleanIsCompleteOrInvalid() {
        #expect(outcome(nil, started: true, bodySent: true, status: 200, bytes: 288) == .complete)
        #expect(outcome(nil, started: true, bodySent: true, status: 200, bytes: 97_056) == .complete)
        #expect(outcome(nil, started: true, bodySent: true, status: 200, bytes: 0, invalid: true) == .invalidAudio)
        #expect(outcome(-1005, started: true, bodySent: true, status: 200, bytes: 9_000, invalid: true) == .startedThenDropped)
    }

    @Test func whatEachOutcomeCosts() {
        typealias Cost = AttemptCost
        #expect(AttemptClassifier.cost(of: .neverSent(.dns)) == Cost(characters: .none, refundsLimiterSlot: true, backoff: .none))
        #expect(AttemptClassifier.cost(of: .notFullySent) == Cost(characters: .none, refundsLimiterSlot: false, backoff: .none))
        #expect(AttemptClassifier.cost(of: .httpStatus(429)) == Cost(characters: .none, refundsLimiterSlot: false, backoff: .byStatus))
        #expect(AttemptClassifier.cost(of: .possiblySent) == Cost(characters: .wholeRequestLost, refundsLimiterSlot: false, backoff: .loss))
        #expect(AttemptClassifier.cost(of: .startedThenDropped) == Cost(characters: .wholeRequestLost, refundsLimiterSlot: false, backoff: .loss))
        #expect(AttemptClassifier.cost(of: .invalidAudio) == Cost(characters: .wholeRequestLost, refundsLimiterSlot: false, backoff: .wasteOnly))
        #expect(AttemptClassifier.cost(of: .complete) == Cost(characters: .used, refundsLimiterSlot: false, backoff: .none))
        // The slot is refunded only when the request was never sent.
        for cause in NeverSentCause.allCases {
            #expect(AttemptClassifier.cost(of: .neverSent(cause)).refundsLimiterSlot)
        }
    }

    @Test func pieceErrorIsRetriedOnceThenReadByTheOnDeviceVoice() {
        #expect(PieceErrorPolicy.decision(rejections: 1) == .retry)
        #expect(PieceErrorPolicy.decision(rejections: 2) == .handToOnDeviceVoice)
    }
}

@Suite struct NetworkPathValues {
    private let en0 = NetworkInterface(kind: .wifi, name: "en0")
    private let cell = NetworkInterface(kind: .cellular, name: "pdp_ip0")

    @Test func networksAreToldApart() {
        let home = NetworkIdentity(primary: en0, networkToken: "home")
        #expect(home.isSameNetwork(as: NetworkIdentity(primary: en0, networkToken: "home")))
        #expect(!home.isSameNetwork(as: NetworkIdentity(primary: cell)))                              // Wi-Fi <-> cellular
        #expect(!home.isSameNetwork(as: NetworkIdentity(primary: en0, networkToken: "cafe")))         // another Wi-Fi network
        #expect(!home.isSameNetwork(as: NetworkIdentity(primary: en0, networkToken: "home", vpnActive: true)))   // VPN up
        // Without a token on one side the interface decides.
        #expect(home.isSameNetwork(as: NetworkIdentity(primary: en0)))
    }

    @Test func hostsCompareWithoutCase() {
        #expect(HostKey("WestUS.tts.speech.microsoft.com") == HostKey("westus.tts.speech.microsoft.com"))
        #expect(HostKey("westus.tts.speech.microsoft.com") != HostKey("eastasia.tts.speech.azure.cn"))
    }

    /// Rule 5: canceled only if the interface it started on is gone AND no bytes for 3 s.
    @Test func aRequestIsCanceledOnlyIfItsInterfaceIsGoneAndItIsSilentForThreeSeconds() {
        let onCellular = NetworkPath.available(NetworkIdentity(primary: cell))
        let both = NetworkPath.available(NetworkIdentity(primary: cell), interfaces: [cell, en0])

        // Interface gone, silent for 3 s.
        #expect(PathChangeCancellation.advice(startedOn: en0, path: onCellular, lastActivityAt: 10, now: 13) == .mayCancel)
        #expect(PathChangeCancellation.advice(startedOn: en0, path: .none, lastActivityAt: 10, now: 13) == .mayCancel)
        // Interface gone, but bytes arrived 1 s ago: a response that is delivering is never aborted.
        #expect(PathChangeCancellation.advice(startedOn: en0, path: onCellular, lastActivityAt: 12, now: 13) == .recheck(at: 15))
        // The primary changed but the old interface is still in the path.
        #expect(PathChangeCancellation.advice(startedOn: en0, path: both, lastActivityAt: 0, now: 100) == .leaveRunning)
        // A path update that leaves the primary interface unchanged cancels nothing.
        #expect(PathChangeCancellation.advice(startedOn: cell, path: onCellular, lastActivityAt: 0, now: 100) == .leaveRunning)
        // Nothing is canceled on a guess.
        #expect(PathChangeCancellation.advice(startedOn: nil, path: onCellular, lastActivityAt: 0, now: 100) == .leaveRunning)
        #expect(PathChangeCancellation.advice(startedOn: en0, path: .unknown, lastActivityAt: 0, now: 100) == .leaveRunning)
    }

    @Test func textRequestsHaveATenSecondIdleTimeoutAndNoTotalTimeout() {
        let timeouts = TextRequestTimeouts()
        #expect(timeouts.idleSeconds == 10)
        #expect(RetryDefaults.pathChangeSilenceBeforeCancelSeconds == 3)
    }
}

@Suite struct ReachabilityCheckRules {
    @Test func passesOnAnyStatusBelow500OtherThan429() {
        for status in [200, 204, 301, 400, 401, 403, 404] {
            #expect(ReachabilityCheck.verdict(for: .answered(status: status, roundTripSeconds: 0.1)) == .passed(roundTripSeconds: 0.1))
        }
        #expect(ReachabilityCheck.verdict(for: .answered(status: 429, roundTripSeconds: 0.1)) == .failed)
        #expect(ReachabilityCheck.verdict(for: .certificateFailure) == .failed)
        #expect(ReachabilityCheck.verdict(for: .noAnswer) == .failed)
        for status in [500, 502, 503, 504] {
            #expect(ReachabilityCheck.verdict(for: .answered(status: status, roundTripSeconds: 0.1)) == .serverTrouble)
        }
    }

    @Test func slowIsOverHalfASecondOrThreeTimesTheMedian() {
        #expect(ReachabilityCheck.median(of: [0.1, 0.2]) == nil)
        #expect(ReachabilityCheck.median(of: [0.3, 0.1, 0.2]) == 0.2)
        #expect(!ReachabilityCheck.isSlow(roundTrip: 0.45, median: nil))
        #expect(ReachabilityCheck.isSlow(roundTrip: 0.51, median: nil))
        #expect(ReachabilityCheck.isSlow(roundTrip: 0.31, median: 0.1))
        #expect(!ReachabilityCheck.isSlow(roundTrip: 0.29, median: 0.1))
        #expect(ReachabilityCheck.isFast(roundTrip: 0.19, median: 0.1))
        #expect(!ReachabilityCheck.isFast(roundTrip: 0.21, median: 0.1))
        #expect(!ReachabilityCheck.isFast(roundTrip: 0.01, median: nil))
    }

    /// Every 5 s for 30 s, every 10 s until 2 min, every 30 s until 10 min, then every 60 s.
    @Test func failedCheckRetriesDecay() {
        func times(_ cadence: CheckCadence, until end: TimeInterval) -> [TimeInterval] {
            var result: [TimeInterval] = [0]
            while let last = result.last, last < end {
                result.append(last + CheckSchedule.interval(elapsed: last, cadence: cadence))
            }
            return result
        }
        #expect(times(.urgent, until: 720) == [0, 5, 10, 15, 20, 25, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120]
            + stride(from: 150, through: 600, by: 30).map { TimeInterval($0) } + [660, 720])
        // 10 s, then the same decay.
        #expect(Array(times(.shortBuffer, until: 150).prefix(6)) == [0, 10, 20, 30, 40, 50])
        #expect(times(.shortBuffer, until: 720).suffix(4) == [570, 600, 660, 720])
        // 30 s, then 60 s.
        #expect(times(.relaxed, until: 720) == stride(from: 0, through: 600, by: 30).map { TimeInterval($0) } + [660, 720])
    }

    @Test func cadenceFollowsHowUrgentlyAudioIsNeeded() {
        func cadence(_ demand: AudioDemand) -> CheckCadence? { CheckSchedule.cadence(for: demand) }
        #expect(cadence(AudioDemand(isPlaying: true, localVoiceActive: true, bufferedSeconds: 0)) == .urgent)
        #expect(cadence(AudioDemand(isPlaying: false, isWaitingForNetwork: true, bufferedSeconds: 0)) == .urgent)
        #expect(cadence(AudioDemand(isPlaying: true, bufferedSeconds: 59)) == .urgent)
        #expect(cadence(AudioDemand(isPlaying: true, bufferedSeconds: 60)) == .shortBuffer)
        #expect(cadence(AudioDemand(isPlaying: true, bufferedSeconds: 179)) == .shortBuffer)
        #expect(cadence(AudioDemand(isPlaying: true, bufferedSeconds: 180)) == .relaxed)
        // A buffering job with nothing waiting for it: the slower cadence.
        #expect(cadence(AudioDemand(isPlaying: false, bufferedSeconds: 0, hasUnfinishedBufferingJob: true)) == .relaxed)
        #expect(cadence(AudioDemand(isPlaying: true, bufferedSeconds: 600, bufferAtTarget: true, hasUnfinishedBufferingJob: true)) == .relaxed)
        // Never while paused by the user or with the buffer at its target.
        #expect(cadence(.paused) == nil)
        #expect(cadence(AudioDemand(isPlaying: false, bufferedSeconds: 0)) == nil)
        #expect(cadence(AudioDemand(isPlaying: true, bufferedSeconds: 600, bufferAtTarget: true)) == nil)
    }

    @Test func checkTimeoutsAndValidityAreThePlans() {
        #expect(RetryDefaults.checkConnectTimeoutSeconds == 8)
        #expect(RetryDefaults.checkAnswerTimeoutSeconds == 3)
        #expect(RetryDefaults.checkValiditySeconds == 5)
        #expect(RetryDefaults.hostSilenceBeforeCheckSeconds == 10)
    }
}
