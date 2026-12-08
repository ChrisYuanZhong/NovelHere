import CoreModel
import Foundation

/// What the reachability check came back with (PLAN 6.7 rule 2). The check is an HTTPS GET
/// to the config's own host with no key and no text; for Azure `/cognitiveservices/voices/list`.
public enum CheckResult: Sendable, Equatable {
    /// Any HTTP answer over valid TLS. `roundTripSeconds` is the time from sending the
    /// request to the status line, on whatever connection was used.
    case answered(status: Int, roundTripSeconds: TimeInterval)
    /// Certificate failure (captive portal, interception, wrong clock).
    case certificateFailure
    /// Timeout, connection failure, or a TLS handshake that did not complete (-1200).
    case noAnswer
    /// Refused locally before a packet left: the system has no path (-1009).
    case noPath
    /// Refused locally by policy: App Transport Security, or a malformed or unsupported
    /// URL (-1000, -1002, -1022). The config cannot work as it is: `configError`.
    case refusedByPolicy
}

public enum CheckVerdict: Sendable, Equatable {
    /// The host answers. It does not prove a full response will arrive; rules 3-6 cover that.
    case passed(roundTripSeconds: TimeInterval)
    /// Leads to `degraded`, with no loss recorded.
    case failed
    /// A 5xx: the network works and the server does not. Leads to `serverTrouble`.
    case serverTrouble
}

public enum ReachabilityCheck {
    /// The check passes on any HTTP status below 500 other than 429 (expected: 401 with an
    /// empty body). A 5xx leads to `serverTrouble`; a 429 or a certificate failure is a
    /// failed check. The result is never read as a verdict on the key: the check's 401
    /// does not exist for `authFailed`.
    public static func verdict(for result: CheckResult) -> CheckVerdict {
        switch result {
        case .answered(let status, let roundTrip):
            if status >= 500 { return .serverTrouble }
            if status == 429 { return .failed }
            return .passed(roundTripSeconds: roundTrip)
        case .certificateFailure, .noAnswer, .noPath, .refusedByPolicy:
            return .failed
        }
    }

    /// The middle value of earlier round trips; nil with fewer than three samples.
    public static func median(of roundTrips: [TimeInterval]) -> TimeInterval? {
        guard roundTrips.count >= 3 else { return nil }
        let sorted = roundTrips.sorted()
        return sorted[sorted.count / 2]
    }

    /// "A slow check is a warning": over three times the running median; over 500 ms
    /// while there is no median yet (fewer than three round trips). [U: thresholds need
    /// device data]
    ///
    /// PLAN 6.7 rule 2 reads "over 500 ms or three times the running median". Taken as
    /// two tests that both always apply, a link whose checks steadily take over 500 ms
    /// (cellular, VPN, a distant region) is "slow" on every check and never leaves the
    /// small-piece ladder although it loses nothing, which costs about a quarter more
    /// counted characters in per-request markup. So the absolute figure is the test for a
    /// link that has no median of its own yet, and the median is the test afterward.
    public static func isSlow(
        roundTrip: TimeInterval, median: TimeInterval?,
        absoluteSeconds: TimeInterval = RetryDefaults.slowCheckSeconds,
        medianFactor: Double = RetryDefaults.slowCheckMedianFactor
    ) -> Bool {
        guard let median else { return roundTrip > absoluteSeconds }
        return roundTrip > median * medianFactor
    }

    /// Rule 4: "faster than twice the healthy median". Never true without a median.
    public static func isFast(
        roundTrip: TimeInterval, median: TimeInterval?, medianFactor: Double = RetryDefaults.fastCheckMedianFactor
    ) -> Bool {
        median.map { roundTrip < $0 * medianFactor } ?? false
    }
}

/// How urgently failed checks are retried (PLAN 6.7 rule 2).
public enum CheckCadence: Sendable, Equatable, CaseIterable {
    /// The on-device voice is playing, playback waits for the network, or under 1 min is
    /// buffered: every 5 s for 30 s, every 10 s until 2 min, every 30 s until 10 min, then
    /// every 60 s.
    case urgent
    /// One to three minutes buffered: 10 s, then the same decay.
    case shortBuffer
    /// More than three minutes buffered, or a buffering job with nothing waiting for it:
    /// 30 s, then 60 s.
    case relaxed
    /// A buffering job running under a background task with nothing playing (design-3
    /// §6.3): every 5 s, without decay, so an outage shorter than about 15 s recovers before
    /// the background limits end the run. Checks carry no key and no text.
    case background
}

public enum CheckSchedule {
    /// Seconds from the end of one failed check to the start of the next. `elapsed` is how
    /// long the sequence has run when the earlier of the two ended; a trigger restarts the
    /// sequence.
    public static func interval(elapsed: TimeInterval, cadence: CheckCadence) -> TimeInterval {
        let decayed = RetryDefaults.checkDecay.first { elapsed < $0.untilSeconds }?.intervalSeconds
            ?? RetryDefaults.checkDecayFinalIntervalSeconds
        switch cadence {
        case .urgent: return decayed
        case .shortBuffer: return max(decayed, RetryDefaults.checkIntervalFloorShortBufferSeconds)
        case .relaxed: return max(decayed, RetryDefaults.checkIntervalFloorRelaxedSeconds)
        case .background: return RetryDefaults.backgroundJobCheckIntervalSeconds
        }
    }

    /// The cadence a demand asks for; nil when no audio is needed, and then no check runs
    /// at all (paused by the user, or the buffer at its target, with no buffering job).
    public static func cadence(for demand: AudioDemand) -> CheckCadence? {
        if demand.playbackNeedsAudio {
            if demand.localVoiceActive || demand.isWaitingForNetwork
                || demand.bufferedSeconds < BufferThresholds.lowWaterSeconds { return .urgent }
            return demand.bufferedSeconds < RetryDefaults.relaxedCheckBufferSeconds ? .shortBuffer : .relaxed
        }
        guard demand.hasUnfinishedBufferingJob else { return nil }
        return demand.runsUnderBackgroundTask ? .background : .relaxed
    }
}

/// Why and how much cloud audio is wanted right now. Checks and text requests exist only
/// while audio is needed (PLAN 6.7 rule 2 "When checks run at all").
public struct AudioDemand: Sendable, Equatable {
    /// Audio is audibly playing: cloud audio from the buffer, or the on-device voice.
    public var isPlaying: Bool
    /// The buffer ran out and playback waits for the cloud ("waiting for network"). This is
    /// not a user pause: checks keep running.
    public var isWaitingForNetwork: Bool
    /// The on-device voice is what is being heard.
    public var localVoiceActive: Bool
    /// Cloud audio ahead of the playhead, in seconds of listening.
    public var bufferedSeconds: TimeInterval
    /// The ahead buffer has reached its target: playback wants nothing more.
    public var bufferAtTarget: Bool
    /// A buffering job exists that is neither finished nor canceled by the user.
    public var hasUnfinishedBufferingJob: Bool
    /// The buffering job runs in the background under a background task (a download with
    /// a `BGContinuedProcessingTask` attached), and nothing plays: failed checks repeat
    /// every 5 s (`CheckCadence.background`, design-3 §6.3).
    public var runsUnderBackgroundTask: Bool

    public init(
        isPlaying: Bool,
        isWaitingForNetwork: Bool = false,
        localVoiceActive: Bool = false,
        bufferedSeconds: TimeInterval,
        bufferAtTarget: Bool = false,
        hasUnfinishedBufferingJob: Bool = false,
        runsUnderBackgroundTask: Bool = false
    ) {
        self.isPlaying = isPlaying
        self.isWaitingForNetwork = isWaitingForNetwork
        self.localVoiceActive = localVoiceActive
        self.bufferedSeconds = bufferedSeconds
        self.bufferAtTarget = bufferAtTarget
        self.hasUnfinishedBufferingJob = hasUnfinishedBufferingJob
        self.runsUnderBackgroundTask = runsUnderBackgroundTask
    }

    /// Paused by the user, no job: nothing is needed, so nothing is sent or checked.
    public static let paused = AudioDemand(isPlaying: false, bufferedSeconds: .infinity)

    /// Playback itself wants cloud audio: playing below the target, on the on-device
    /// voice, or waiting for the network.
    public var playbackNeedsAudio: Bool {
        isWaitingForNetwork || localVoiceActive || (isPlaying && !bufferAtTarget)
    }

    var needsAudio: Bool { playbackNeedsAudio || hasUnfinishedBufferingJob }
}
