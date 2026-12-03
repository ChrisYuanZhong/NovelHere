import CoreModel
import Foundation
import Testing
@testable import TTSControl

// The quota reviewer's fuzz, kept as a regression test: random events against one gate, with
// the invariants of PLAN 6.7 checked at every text start. It found two early attempts of
// rule 4 less than 60 s apart (down to 0 s) in about a third of its seeds.
//
// At every text request:
// - never with no path;
// - outside `healthy`: a check passed in the previous 5 s on the session the permit names,
//   and nothing else is in flight;
// - in `healthy`: such a check, or a byte from the host in the previous 10 s on that session;
// - in `degraded`: at most 80 characters;
// - inside a loss gap: at most 80 characters, and 60 s or more after the previous early attempt.
@Suite struct RetryInvariantFuzz {
    @Test(arguments: Array(1...300) as [UInt64])
    func invariantsHoldUnderRandomEvents(seed: UInt64) {
        var rng = SplitMix64(seed: seed)
        let h = GateHarness()
        h.userSize = [700, 1000, 300, 60][Int(rng.next() % 4)]
        var flights: [(token: TextToken<String>, permit: TextPermit<String>)] = []
        var lastPassedCheck: (at: TimeInterval, session: SessionGeneration)?
        var lastByte: (at: TimeInterval, session: SessionGeneration)?
        /// `hostAnswered`: an answer from the host that names no session.
        var lastHostAnswer: TimeInterval?
        var pathNone = false
        var overridden = false
        var knownGapUntil: TimeInterval?
        var lastEarly: TimeInterval?
        var problems: [String] = []
        var begins = 0, earlies = 0, nonHealthy = 0
        let paths: [NetworkPath] = [.wifi, .wifi, .cellular, .otherWifi, .wifiWithVPN, .none]

        func runCheck(_ result: CheckResult) {
            guard let permit = h.action().checkPermit, let token = h.beginCheck(permit) else { return }
            if pathNone && !permit.isForced { problems.append("check with no path at \(h.now)") }
            let effective: CheckResult = pathNone ? .noPath : result
            let verdict = h.finishCheck(token, effective)
            if case .passed = verdict { lastPassedCheck = (h.now, token.session) }
        }

        for step in 0..<1500 {
            // remember an open loss gap
            if case .sendNothing(.lossBackoff, let wake?) = h.action() { knownGapUntil = wake }
            let roll = Int(rng.next() % 100)
            switch roll {
            case 0..<22:
                h.advance([0.3, 0.3, 1, 1, 2, 4, 6, 11, 16, 31, 61, 130, 301, 700][Int(rng.next() % 14)])
            case 22..<40:
                let r: [CheckResult] = [.ok, .ok, .ok, .noAnswer, .certificateFailure, .answered(status: 503, roundTripSeconds: 0.1), .answered(status: 401, roundTripSeconds: 0.9), .answered(status: 429, roundTripSeconds: 0.1)]
                runCheck(r[Int(rng.next() % UInt64(r.count))])
            case 40..<62:
                let purpose: TextPurpose = [.playback, .playback, .interactive, .buffering][Int(rng.next() % 4)]
                if purpose == .buffering {
                    h.demand = AudioDemand(isPlaying: rng.next() % 2 == 0, bufferedSeconds: 400, bufferAtTarget: true, hasUnfinishedBufferingJob: true)
                } else {
                    h.demand = AudioDemand(isPlaying: true, localVoiceActive: rng.next() % 4 == 0, bufferedSeconds: [0, 20, 90, 400][Int(rng.next() % 4)])
                }
                if rng.next() % 5 != 0 { runCheck(rng.next() % 6 == 0 ? .noAnswer : .ok) }
                let stateBefore = h.state()
                if let started = h.begin("a", purpose) {
                    let now = h.now
                    begins += 1
                    if stateBefore != .healthy { nonHealthy += 1 }
                    if pathNone && !overridden { problems.append("step \(step): text with no path at \(now)") }
                    let checkOK = lastPassedCheck.map { now - $0.at <= 5 && $0.session == started.permit.session } ?? false
                    let bytesOK = (lastByte.map { now - $0.at <= 10 && $0.session == started.permit.session } ?? false)
                        || (lastHostAnswer.map { now - $0 <= 10 } ?? false)
                    if stateBefore != .healthy, !checkOK {
                        problems.append("step \(step): text in \(String(describing: stateBefore)) at \(now) without a passed check on its session in 5 s")
                    }
                    if stateBefore == .healthy, !checkOK, !bytesOK {
                        problems.append("step \(step): text in healthy at \(now) with neither check (5 s) nor bytes (10 s) on session \(started.permit.session)")
                    }
                    if stateBefore != .healthy, !flights.isEmpty {
                        problems.append("step \(step): second in flight in \(String(describing: stateBefore))")
                    }
                    if stateBefore == .degraded, started.permit.maxCharacters > 80 {
                        problems.append("step \(step): degraded piece of \(started.permit.maxCharacters)")
                    }
                    if let gap = knownGapUntil, now < gap {
                        if let last = lastEarly, now - last < 60 { problems.append("step \(step): two early attempts \(now - last) s apart") }
                        lastEarly = now
                        earlies += 1
                        if started.permit.maxCharacters > 80 { problems.append("step \(step): early attempt of \(started.permit.maxCharacters)") }
                    }
                    flights.append(started)
                }
            case 62..<82:
                guard !flights.isEmpty else { break }
                let flight = flights.remove(at: Int(rng.next() % UInt64(flights.count)))
                let results: [TextResult] = [
                    .complete(), .complete(), .complete(), .complete(fasterThanPlayback: false),
                    .possiblySent(), .possiblySent(), .dropped(keptCounted: 50, deliveredCharacters: 30),
                    .possiblySent(canceledBecauseNetworkWentAway: true),
                    .http(503), .http(400), .neverSent(.connection), .notFullySent, .invalidAudio,
                ]
                let result = results[Int(rng.next() % UInt64(results.count))]
                let before = h.gate.isOffline
                h.finish(flight.token, result)
                switch result.outcome {
                case .complete, .httpStatus, .startedThenDropped, .invalidAudio: lastByte = (h.now, flight.token.session)
                default: break
                }
                if case .possiblySent = result.outcome { knownGapUntil = nil }
                if case .startedThenDropped = result.outcome { knownGapUntil = nil }
                if case .complete = result.outcome, result.deliveredFasterThanPlayback { knownGapUntil = nil }
                if before != h.gate.isOffline { overridden = false }
            case 82..<90:
                let path = paths[Int(rng.next() % UInt64(paths.count))]
                h.pathChanged(path)
                pathNone = path == .none
                overridden = false
            case 90..<93: h.gate.playbackCommand(now: h.now)
            case 93..<95: h.gate.userRetry(now: h.now)
            case 95..<97: h.gate.foreground(now: h.now)
            case 97..<99: h.gate.resumedFromSuspension(now: h.now)
            default:
                h.gate.hostAnswered(GateHarness.host, now: h.now)
                lastHostAnswer = h.now
            }
            overridden = pathNone && !h.gate.isOffline
        }
        #expect(problems.isEmpty, "\(problems.prefix(4))")
        // Not vacuous: text was sent, also outside `healthy`.
        #expect(begins > 10 && nonHealthy > 0)
        _ = earlies
    }
}
