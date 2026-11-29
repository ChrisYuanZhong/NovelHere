import CoreModel
import Foundation
import Testing
@testable import TTSControl

// All times are multiples of 0.25 s so floating-point sums are exact.

private func makeLimiter(_ adjust: (inout RateLimiterConfiguration) -> Void = { _ in }) -> (SlidingWindowRateLimiter, ManualTimeSource) {
    var configuration = RateLimiterConfiguration()
    adjust(&configuration)
    let clock = ManualTimeSource()
    return (SlidingWindowRateLimiter(configuration: configuration, clock: clock), clock)
}

private extension AcquireResult {
    var ticket: RateLimitTicket? {
        if case .granted(let ticket) = self { ticket } else { nil }
    }
}

/// Grants and immediately completes one request per second; returns the tickets.
@discardableResult
private func burst(_ count: Int, _ requestClass: RequestClass, on limiter: SlidingWindowRateLimiter, clock: ManualTimeSource) -> [RateLimitTicket] {
    var tickets: [RateLimitTicket] = []
    for index in 0..<count {
        if index > 0 || limiter.usage().startsInWindow > 0 { clock.advance(by: 1) }
        guard let ticket = limiter.tryAcquire(requestClass, isPlaying: false).ticket else {
            Issue.record("request \(index) of the burst was not granted")
            return tickets
        }
        limiter.completed(ticket)
        tickets.append(ticket)
    }
    return tickets
}

@Suite struct RateLimiterTests {
    @Test func defaultsMatchThePlan() {
        let configuration = RateLimiterConfiguration()
        #expect(configuration.windowSeconds == 60)
        #expect(configuration.maxStartsPerWindow == 18)
        #expect(configuration.minSpacingSeconds == 1)
        #expect(configuration.downloadMaxStartsPerWindow == 12)
        // PLAN 6.5: downloads at most 2 in flight, 1 while audio is playing.
        #expect(configuration.maxInFlightDownload == 2)
        #expect(configuration.maxInFlightDownloadWhilePlaying == 1)
        #expect(configuration.downloadYieldAfterSeconds == 5)
    }

    @Test func inFlightPlaybackRuleFromBufferState() {
        let configuration = RateLimiterConfiguration()
        #expect(configuration.maxInFlightPlayback(bufferedSeconds: 600, deficitSeconds: 0) == 1)
        #expect(configuration.maxInFlightPlayback(bufferedSeconds: 60, deficitSeconds: 120) == 1)
        #expect(configuration.maxInFlightPlayback(bufferedSeconds: 59, deficitSeconds: 0) == 2)
        #expect(configuration.maxInFlightPlayback(bufferedSeconds: 400, deficitSeconds: 121) == 2)
    }

    @Test func eighteenStartsThenTheWindowIsFullUntilTheOldestExpires() {
        let (limiter, clock) = makeLimiter()
        burst(18, .playback, on: limiter, clock: clock)   // starts at t = 0...17
        clock.advance(by: 1)
        #expect(limiter.tryAcquire(.playback, isPlaying: true) == .retry(at: 60))
        #expect(limiter.tryAcquire(.interactive, isPlaying: true) == .retry(at: 60))

        clock.advance(by: 41.75)   // t = 59.75
        #expect(limiter.tryAcquire(.playback, isPlaying: true) == .retry(at: 60))
        clock.advance(by: 0.25)    // t = 60: the start at 0 has left the window
        #expect(limiter.tryAcquire(.playback, isPlaying: true).ticket != nil)
        #expect(limiter.usage().startsInWindow == 18)
    }

    @Test func startsAreAtLeastOneSecondApart() {
        let (limiter, clock) = makeLimiter()
        #expect(limiter.tryAcquire(.interactive, isPlaying: false).ticket != nil)
        clock.advance(by: 0.5)
        #expect(limiter.tryAcquire(.download, isPlaying: false) == .retry(at: 1))
        #expect(limiter.tryAcquire(.playback, isPlaying: false) == .retry(at: 1))
        clock.advance(by: 0.5)
        #expect(limiter.tryAcquire(.playback, isPlaying: false).ticket != nil)
    }

    @Test func downloadsAreCappedAtTwelveAndLeaveTheRestToPlayback() {
        let (limiter, clock) = makeLimiter()
        burst(12, .download, on: limiter, clock: clock)   // t = 0...11
        clock.advance(by: 1)
        #expect(limiter.tryAcquire(.download, isPlaying: false) == .retry(at: 60))
        // The remaining six slots are still there for playback.
        burst(6, .playback, on: limiter, clock: clock)
        #expect(limiter.usage().startsInWindow == 18)
        #expect(limiter.usage().downloadStartsInWindow == 12)
    }

    @Test func inFlightLimitsPerClass() {
        let (limiter, clock) = makeLimiter()

        // Playback: one at steady state.
        let first = limiter.tryAcquire(.playback, isPlaying: true, bufferedSeconds: 600, deficitSeconds: 0).ticket
        #expect(first != nil)
        clock.advance(by: 1)
        #expect(limiter.tryAcquire(.playback, isPlaying: true, bufferedSeconds: 600, deficitSeconds: 0) == .waitForCompletion)
        // Two when below low water, or with a deficit over two minutes.
        let second = limiter.tryAcquire(.playback, isPlaying: true, bufferedSeconds: 40, deficitSeconds: 0).ticket
        #expect(second != nil)
        clock.advance(by: 1)
        #expect(limiter.tryAcquire(.playback, isPlaying: true, bufferedSeconds: 40, deficitSeconds: 500) == .waitForCompletion)

        // Interactive has its own extra slot.
        let seek = limiter.tryAcquire(.interactive, isPlaying: true).ticket
        #expect(seek != nil)
        clock.advance(by: 1)
        #expect(limiter.tryAcquire(.interactive, isPlaying: true) == .waitForCompletion)
        #expect(limiter.usage().inFlight == [.playback: 2, .interactive: 1])

        // Downloads: one in flight while playing, two at any time.
        let download = limiter.tryAcquire(.download, isPlaying: true).ticket
        #expect(download != nil)
        clock.advance(by: 1)
        #expect(limiter.tryAcquire(.download, isPlaying: true) == .waitForCompletion)
        #expect(limiter.tryAcquire(.download, isPlaying: false).ticket != nil)
        clock.advance(by: 1)
        #expect(limiter.tryAcquire(.download, isPlaying: false) == .waitForCompletion)

        // Completion frees the slot but not the window entry.
        clock.advance(by: 1)
        limiter.completed(first!)
        #expect(limiter.tryAcquire(.playback, isPlaying: true, bufferedSeconds: 40).ticket != nil)
        #expect(limiter.usage().startsInWindow == 6)
    }

    /// PLAN 6.5: a voice-list fetch with the key takes a slot; the keyless reachability
    /// check is not a request class at all and never touches the limiter.
    @Test func aKeyedVoiceListFetchTakesASlotAndChecksDoNot() {
        let (limiter, clock) = makeLimiter()
        #expect(!RequestClass.allCases.contains { "\($0)".lowercased().contains("check") })
        burst(17, .playback, on: limiter, clock: clock)
        clock.advance(by: 1)
        let fetch = limiter.tryAcquire(.voiceList, isPlaying: true).ticket
        #expect(fetch != nil)
        #expect(limiter.usage().startsInWindow == 18)
        #expect(limiter.usage().inFlight == [.voiceList: 1])
        clock.advance(by: 1)
        // The window is full: the fetch counted like a synthesis request.
        #expect(limiter.tryAcquire(.playback, isPlaying: true) == .retry(at: 60))
        #expect(limiter.tryAcquire(.voiceList, isPlaying: true) == .waitForCompletion)
        // It is not a download: the download share is untouched.
        #expect(limiter.usage().downloadStartsInWindow == 0)
    }

    /// PLAN 6.5: a slot is refunded only when the request was never sent.
    @Test func theSlotIsRefundedOnlyForARequestThatWasNeverSent() {
        let outcomes: [AttemptOutcome] = [
            .neverSent(.noPath), .neverSent(.dns), .neverSent(.connection), .neverSent(.tls), .neverSent(.policy),
            .notFullySent, .possiblySent, .startedThenDropped, .silentAudio, .complete,
            .httpStatus(400), .httpStatus(401), .httpStatus(429), .httpStatus(503),
        ]
        for outcome in outcomes {
            let (limiter, _) = makeLimiter()
            let ticket = limiter.tryAcquire(.playback, isPlaying: true).ticket!
            limiter.settle(ticket, refund: AttemptClassifier.cost(of: outcome).refundsLimiterSlot)
            let neverSent = if case .neverSent = outcome { true } else { false }
            #expect(limiter.usage().startsInWindow == (neverSent ? 0 : 1), "\(outcome)")
            #expect(limiter.usage().inFlight.isEmpty)
        }
    }

    @Test func usageReportsWhatTheRateLimitRuleNeeds() {
        let (limiter, clock) = makeLimiter()
        #expect(limiter.usage().oldestStartInWindow == nil)
        #expect(!limiter.usage().rateLimitContext.perMinuteLimitWasReachable)
        clock.advance(by: 5)
        burst(9, .playback, on: limiter, clock: clock)   // starts at t = 5...13
        let usage = limiter.usage()
        #expect(usage.oldestStartInWindow == 5)
        #expect(usage.maxStartsPerWindow == 18)
        // Half of HereBook's own starts were used: another app on the key can have filled the rest.
        #expect(usage.rateLimitContext.perMinuteLimitWasReachable)
        #expect(usage.rateLimitContext == RateLimitContext(requestsInFlight: 1, startsInWindow: 9, oldestStartInWindow: 5, maxStartsPerWindow: 18))
    }

    @Test func refundRestoresWindowCapacity() {
        let (limiter, clock) = makeLimiter()
        burst(17, .playback, on: limiter, clock: clock)   // t = 0...16
        clock.advance(by: 1)
        let unsent = limiter.tryAcquire(.playback, isPlaying: true).ticket!   // t = 17, still in flight
        clock.advance(by: 1)   // t = 18
        #expect(limiter.tryAcquire(.playback, isPlaying: true, bufferedSeconds: 0) == .retry(at: 60))

        limiter.refund(unsent)
        limiter.refund(unsent)   // refunding twice changes nothing more
        #expect(limiter.usage().startsInWindow == 17)
        let replacement = limiter.tryAcquire(.playback, isPlaying: true).ticket
        #expect(replacement != nil)
        replacement.map(limiter.completed)
        clock.advance(by: 1)
        #expect(limiter.tryAcquire(.playback, isPlaying: true) == .retry(at: 60))
    }

    @Test func refundRestoresTheDownloadShareAndFreesTheInFlightSlot() {
        let (limiter, clock) = makeLimiter()
        burst(11, .download, on: limiter, clock: clock)
        clock.advance(by: 1)
        let unsent = limiter.tryAcquire(.download, isPlaying: false).ticket!   // the 12th, still in flight
        clock.advance(by: 1)
        #expect(limiter.tryAcquire(.download, isPlaying: false) == .retry(at: 60))
        limiter.refund(unsent)
        let again = limiter.tryAcquire(.download, isPlaying: true).ticket
        #expect(again != nil)

        clock.advance(by: 1)
        #expect(limiter.tryAcquire(.download, isPlaying: true) == .waitForCompletion)
        limiter.refund(again!)   // a refund also ends the request
        #expect(limiter.tryAcquire(.download, isPlaying: true).ticket != nil)
    }

    @Test func refundDoesNotRefundTheSpacing() {
        let (limiter, clock) = makeLimiter()
        let ticket = limiter.tryAcquire(.playback, isPlaying: true).ticket!
        limiter.refund(ticket)
        clock.advance(by: 0.25)
        #expect(limiter.tryAcquire(.playback, isPlaying: true) == .retry(at: 1))
    }

    /// Twelve downloads and six playback requests fill the window. A playback request then
    /// waits 42 s for the oldest start to expire. When it does, a download that asks first
    /// would fit (11 downloads, 17 starts) but must leave the slot to the waiting request.
    @Test func aDownloadNeverTakesTheSlotAWaitingPlaybackRequestWasPromised() {
        let (limiter, clock) = makeLimiter()
        burst(12, .download, on: limiter, clock: clock)   // t = 0...11
        burst(6, .playback, on: limiter, clock: clock)    // t = 12...17
        clock.advance(by: 1)   // t = 18
        #expect(limiter.tryAcquire(.playback, isPlaying: true) == .retry(at: 60))

        clock.advance(by: 42)  // t = 60
        #expect(limiter.tryAcquire(.download, isPlaying: true) == .retry(at: 61))
        #expect(limiter.tryAcquire(.playback, isPlaying: true).ticket != nil)
        clock.advance(by: 1)
        #expect(limiter.tryAcquire(.download, isPlaying: true).ticket != nil)
    }

    @Test func aWaitingRequestGoesBeforeDownloadsHoweverShortItHasWaited() {
        let (limiter, clock) = makeLimiter()
        #expect(limiter.tryAcquire(.playback, isPlaying: false).ticket != nil)
        clock.advance(by: 0.5)
        #expect(limiter.tryAcquire(.interactive, isPlaying: false) == .retry(at: 1))   // waiting since 0.5
        clock.advance(by: 0.5)
        #expect(limiter.tryAcquire(.download, isPlaying: false) == .retry(at: 2))
        #expect(limiter.tryAcquire(.interactive, isPlaying: false).ticket != nil)
        clock.advance(by: 1)
        #expect(limiter.tryAcquire(.download, isPlaying: false).ticket != nil)
    }

    /// A playback request held back by its in-flight limit: downloads go on for 5 s, then
    /// stop until it has been served.
    @Test func downloadsYieldToAPlaybackRequestThatHasWaitedFiveSecondsForItsSlot() {
        let (limiter, clock) = makeLimiter()
        let slow = limiter.tryAcquire(.playback, isPlaying: true).ticket!   // t = 0, still in flight
        clock.advance(by: 1)
        #expect(limiter.tryAcquire(.playback, isPlaying: true) == .waitForCompletion)   // waiting since 1

        clock.advance(by: 1)   // t = 2
        let download = limiter.tryAcquire(.download, isPlaying: true).ticket
        #expect(download != nil)
        download.map(limiter.completed)

        clock.advance(by: 3.75)   // t = 5.75: waited 4.75 s
        let second = limiter.tryAcquire(.download, isPlaying: true).ticket
        #expect(second != nil)
        second.map(limiter.completed)

        clock.advance(by: 1.25)   // t = 7: waited 6 s
        #expect(limiter.tryAcquire(.download, isPlaying: true) == .retry(at: 8))
        clock.advance(by: 1)      // t = 8: the slow request ends; the waiting one may come back
        limiter.completed(slow)
        #expect(limiter.tryAcquire(.download, isPlaying: true) == .retry(at: 9))
        #expect(limiter.tryAcquire(.playback, isPlaying: true).ticket != nil)
        clock.advance(by: 1)
        #expect(limiter.tryAcquire(.download, isPlaying: true).ticket != nil)
    }

    @Test func cancelledOrAbandonedWaitersStopBlockingDownloads() {
        func fillAndWait() -> (SlidingWindowRateLimiter, ManualTimeSource) {
            let (limiter, clock) = makeLimiter()
            burst(12, .download, on: limiter, clock: clock)
            burst(6, .playback, on: limiter, clock: clock)
            clock.advance(by: 1)
            #expect(limiter.tryAcquire(.playback, isPlaying: true) == .retry(at: 60))
            clock.advance(by: 42)
            return (limiter, clock)
        }

        // Cancelled explicitly (a superseded seek).
        let (cancelled, _) = fillAndWait()
        cancelled.cancelWaiting(.playback)
        #expect(cancelled.tryAcquire(.download, isPlaying: true).ticket != nil)

        // Never retried: forgotten 5 s after the time it was told to come back.
        let (abandoned, clock) = fillAndWait()
        #expect(abandoned.tryAcquire(.download, isPlaying: true) == .retry(at: 61))
        clock.advance(by: 5)    // t = 65: still inside the expiry
        #expect(abandoned.tryAcquire(.download, isPlaying: true) == .retry(at: 66))
        clock.advance(by: 0.25)
        #expect(abandoned.tryAcquire(.download, isPlaying: true).ticket != nil)
    }

    @Test func limitsArePerInstance() {
        let clock = ManualTimeSource()
        let keyA = SlidingWindowRateLimiter(clock: clock)
        let keyB = SlidingWindowRateLimiter(clock: clock)
        burst(18, .playback, on: keyA, clock: clock)
        clock.advance(by: 1)
        #expect(keyA.tryAcquire(.playback, isPlaying: true) == .retry(at: 60))
        #expect(keyB.tryAcquire(.playback, isPlaying: true).ticket != nil)
        keyA.noteRateLimited()
        #expect(keyA.usage().downloadSpacingSeconds == 15)
        #expect(keyB.usage().downloadSpacingSeconds == nil)
    }

    // MARK: - Reduced download rate after a 429

    /// Greedy downloads after a 429: one per 15 s for a minute, then 7.5 s, then 6 s, then normal.
    @Test func downloadsRestartSlowlyAfterA429() {
        let (limiter, clock) = makeLimiter()
        limiter.noteRateLimited()
        var grants: [TimeInterval] = []
        var spacings: [TimeInterval: TimeInterval?] = [:]
        while clock.now() <= 200 {
            if let ticket = limiter.tryAcquire(.download, isPlaying: false).ticket {
                limiter.completed(ticket)
                grants.append(ticket.startedAt)
                spacings[ticket.startedAt] = limiter.usage().downloadSpacingSeconds
            }
            clock.advance(by: 0.5)
        }
        #expect(grants.filter { $0 <= 60 } == [0, 15, 30, 45, 60])
        #expect(grants.filter { $0 >= 60 && $0 <= 120 } == [60, 67.5, 75, 82.5, 90, 97.5, 105, 112.5, 120])
        #expect(grants.filter { $0 >= 120 && $0 <= 180 } == [120, 126, 132, 138, 144, 150, 156, 162, 168, 174, 180])
        #expect(grants.filter { $0 > 180 && $0 <= 183 } == [181, 182])   // back to normal spacing
        #expect(spacings[45] == 15)
        #expect(spacings[60] == 7.5)
        #expect(spacings[120] == 6)
        #expect(spacings[180] == .some(nil))
    }

    @Test func aNew429HalvesTheDownloadRateAgain() {
        let (limiter, _) = makeLimiter()
        limiter.noteRateLimited()
        #expect(limiter.usage().downloadSpacingSeconds == 15)
        limiter.noteRateLimited()
        #expect(limiter.usage().downloadSpacingSeconds == 30)
        limiter.noteRateLimited()
        limiter.noteRateLimited()
        #expect(limiter.usage().downloadSpacingSeconds == 60)   // capped at one per window

        // Recovery from a doubled spacing rejoins the ladder below it.
        let (second, secondClock) = makeLimiter()
        second.noteRateLimited()
        second.noteRateLimited()   // 30 s
        #expect(second.tryAcquire(.download, isPlaying: false).ticket != nil)
        secondClock.advance(by: 29.75)
        #expect(second.tryAcquire(.download, isPlaying: false) == .retry(at: 30))
        secondClock.advance(by: 30.25)   // t = 60: the 30 s stage has lasted a minute
        #expect(second.tryAcquire(.download, isPlaying: false).ticket != nil)
        #expect(second.usage().downloadSpacingSeconds == 15)

        // In the 7.5 s stage, a new 429 goes back to 15 s. (The requests here never finish;
        // the in-flight limit of two is not what this test is about.)
        let (third, thirdClock) = makeLimiter { $0.maxInFlightDownload = .max }
        third.noteRateLimited()
        #expect(third.tryAcquire(.download, isPlaying: false).ticket != nil)
        thirdClock.advance(by: 60)
        #expect(third.tryAcquire(.download, isPlaying: false).ticket != nil)
        #expect(third.usage().downloadSpacingSeconds == 7.5)
        third.noteRateLimited()
        #expect(third.usage().downloadSpacingSeconds == 15)
        thirdClock.advance(by: 14.75)
        #expect(third.tryAcquire(.download, isPlaying: false) == .retry(at: 75))
    }

    @Test func theDownloadSlowdownDoesNotSlowPlayback() {
        let (limiter, clock) = makeLimiter()
        limiter.noteRateLimited()
        #expect(limiter.tryAcquire(.download, isPlaying: false).ticket != nil)
        clock.advance(by: 1)
        #expect(limiter.tryAcquire(.download, isPlaying: false) == .retry(at: 15))
        let playback = limiter.tryAcquire(.playback, isPlaying: false).ticket
        #expect(playback != nil)
    }

    // MARK: - Starvation

    /// Greedy downloads next to playback at 5 requests per minute: the download share
    /// leaves the window open, so playback only ever waits for the 1 s spacing.
    @Test func greedyDownloadsNeverDelayNormalPlaybackBeyondTheSpacing() {
        let (limiter, clock) = makeLimiter()
        var downloadInFlight: (ticket: RateLimitTicket, doneAt: TimeInterval)?
        var playbackInFlight: (ticket: RateLimitTicket, doneAt: TimeInterval)?
        var playbackWantedSince: TimeInterval?
        var worstWait: TimeInterval = 0
        var downloads = 0, playbacks = 0

        while clock.now() < 600 {
            let now = clock.now()
            if let request = downloadInFlight, request.doneAt <= now {
                limiter.completed(request.ticket)
                downloadInFlight = nil
            }
            if let request = playbackInFlight, request.doneAt <= now {
                limiter.completed(request.ticket)
                playbackInFlight = nil
            }
            if now.truncatingRemainder(dividingBy: 12) == 0, playbackWantedSince == nil {
                playbackWantedSince = now
            }
            // The download scheduler asks first on every step.
            if let ticket = limiter.tryAcquire(.download, isPlaying: true).ticket {
                downloadInFlight = (ticket, now + 3)
                downloads += 1
            }
            if let since = playbackWantedSince, let ticket = limiter.tryAcquire(.playback, isPlaying: true).ticket {
                worstWait = max(worstWait, now - since)
                playbackWantedSince = nil
                playbackInFlight = (ticket, now + 2)
                playbacks += 1
            }
            clock.advance(by: 0.25)
        }
        #expect(playbacks == 50)
        #expect(worstWait <= 1)
        #expect(downloads >= 110)   // close to the full 12 per minute
    }

    /// Playback demand of 15 per minute (far above the 0.3-3 it needs) next to greedy
    /// downloads that always ask first. The window stays full, so playback does wait for
    /// starts to expire, but no download is ever granted ahead of a waiting request, and
    /// downloads only get the slots playback leaves over.
    @Test func underContentionPlaybackIsServedFirstAndDownloadsGetTheRest() {
        let (limiter, clock) = makeLimiter()
        var playbackQueue = 0
        var playbackWaitingSince: TimeInterval?
        var downloads = 0, playbacks = 0, worstWait: TimeInterval = 0

        while clock.now() < 900 {
            let now = clock.now()
            if now.truncatingRemainder(dividingBy: 4) == 0 { playbackQueue += 1 }   // 15 per minute
            switch limiter.tryAcquire(.download, isPlaying: false) {
            case .granted(let ticket):
                limiter.completed(ticket)
                downloads += 1
                #expect(playbackWaitingSince == nil, "download granted at \(now) ahead of a waiting playback request")
            default:
                break
            }
            if playbackQueue > 0 {
                switch limiter.tryAcquire(.playback, isPlaying: false, bufferedSeconds: 0) {
                case .granted(let ticket):
                    limiter.completed(ticket)
                    if let since = playbackWaitingSince { worstWait = max(worstWait, now - since) }
                    playbackWaitingSince = nil
                    playbackQueue -= 1
                    playbacks += 1
                case .retry:
                    if playbackWaitingSince == nil { playbackWaitingSince = now }
                case .waitForCompletion:
                    Issue.record("nothing is in flight")
                }
            }
            clock.advance(by: 0.25)
        }
        #expect(playbacks + downloads == 18 * 15)   // the window was used in full
        #expect(playbacks >= 210)                   // 15 per minute after the first window
        #expect(downloads >= 30 && downloads <= 60) // 12 at the start, then about 3 per minute
        #expect(worstWait < 60)                     // never longer than one window
        #expect(playbackQueue <= 12)
    }

    // MARK: - Randomised invariants

    @Test(arguments: Array(1...12) as [UInt64])
    func randomSchedulesNeverBreakAnInvariant(seed: UInt64) {
        var generator = SplitMix64(seed: seed)
        let clock = ManualTimeSource()
        let configuration = RateLimiterConfiguration()
        let limiter = SlidingWindowRateLimiter(configuration: configuration, clock: clock)

        struct Grant {
            let ticket: RateLimitTicket
            var refunded = false
        }
        var grants: [Grant] = []
        var outstanding: [RateLimitTicket] = []
        var busiestWindow = 0

        /// Starts that count right now, by brute force over everything ever granted.
        func liveStarts(at now: TimeInterval, downloadsOnly: Bool) -> Int {
            grants.count { grant in
                !grant.refunded && grant.ticket.startedAt + 60 > now
                    && (!downloadsOnly || grant.ticket.requestClass == .download)
            }
        }

        for _ in 0..<5000 {
            clock.advance(by: [0, 0.25, 0.25, 0.5, 0.5, 1, 1.25, 3].randomElement(using: &generator)!)
            let now = clock.now()

            switch Int.random(in: 0..<10, using: &generator) {
            case 0..<6:
                let requestClass: RequestClass = [.download, .download, .download, .playback, .playback, .interactive].randomElement(using: &generator)!
                let isPlaying = Bool.random(using: &generator)
                let buffered: TimeInterval = [10, 90, .infinity].randomElement(using: &generator)!
                let deficit: TimeInterval = [0, 200].randomElement(using: &generator)!

                let inFlight = outstanding.count { $0.requestClass == requestClass }
                let inFlightLimit: Int = switch requestClass {
                case .interactive: 1
                case .playback: buffered < 60 || deficit > 120 ? 2 : 1
                case .download: isPlaying ? 1 : 2
                case .voiceList: 1
                }
                let total = liveStarts(at: now, downloadsOnly: false)
                let downloadTotal = liveStarts(at: now, downloadsOnly: true)
                let spacingOK = grants.last.map { now >= $0.ticket.startedAt + 1 } ?? true

                switch limiter.tryAcquire(requestClass, isPlaying: isPlaying, bufferedSeconds: buffered, deficitSeconds: deficit) {
                case .granted(let ticket):
                    #expect(ticket.startedAt == now && ticket.requestClass == requestClass)
                    #expect(inFlight < inFlightLimit)
                    #expect(spacingOK)
                    #expect(total < 18)
                    if requestClass == .download { #expect(downloadTotal < 12) }
                    grants.append(Grant(ticket: ticket))
                    outstanding.append(ticket)
                    busiestWindow = max(busiestWindow, total + 1)
                case .retry(let time):
                    #expect(time > now)
                    #expect(inFlight < inFlightLimit)
                    // Playback and interactive are only ever held back by the window or the spacing.
                    if requestClass != .download { #expect(!spacingOK || total >= 18) }
                case .waitForCompletion:
                    #expect(inFlight >= inFlightLimit)
                }

            case 6..<9:
                guard !outstanding.isEmpty else { continue }
                let ticket = outstanding.remove(at: Int.random(in: 0..<outstanding.count, using: &generator))
                limiter.completed(ticket)

            default:
                guard !outstanding.isEmpty else { continue }
                let ticket = outstanding.remove(at: Int.random(in: 0..<outstanding.count, using: &generator))
                limiter.refund(ticket)
                grants[grants.firstIndex { $0.ticket == ticket }!].refunded = true
            }
        }

        // Brute force over what reached the server: any 60 s interval ending at a start.
        let sent = grants.filter { !$0.refunded }.map(\.ticket)
        for ticket in sent {
            let window = sent.filter { $0.startedAt <= ticket.startedAt && $0.startedAt + 60 > ticket.startedAt }
            #expect(window.count <= 18)
            #expect(window.count { $0.requestClass == .download } <= 12)
        }
        for (earlier, later) in zip(grants, grants.dropFirst()) {
            #expect(later.ticket.startedAt - earlier.ticket.startedAt >= 1)
        }
        #expect(Set(grants.map(\.ticket.id)).count == grants.count)
        #expect(busiestWindow == 18)   // the limiter is not more cautious than its limit
        #expect(grants.contains { $0.refunded })
    }
}
