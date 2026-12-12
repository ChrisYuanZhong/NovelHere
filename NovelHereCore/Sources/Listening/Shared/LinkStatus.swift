import CoreModel
import Foundation
import ListeningContracts
import TTSControl

/// PLAN 6.7's state of a config, without payloads, plus the reasons a config can be out
/// that are not a state of `CloudGate`. What the UI shows next to a config and in 听书
/// ("current voice and health"); the app localizes it.
public enum LinkState: String, Sendable, Hashable, Codable, CaseIterable {
    case healthy, offline, degraded, recovering, serverTrouble, rateLimited
    case quotaSuspected, quotaExhausted, authFailed, configError
    /// The secret store could not be read (`LocalRequestFailure.secretStoreUnavailable`,
    /// for example before the first unlock): no text is sent until a trigger.
    case secretsUnavailable
    /// No key is stored for the config: it is not offered to the gate at all.
    case missingKey
    /// The config is of a shape v1 cannot use (`StoredConfigReader.Kind.unsupported`) or
    /// is disabled by the user.
    case unusable

    public init(_ state: CloudState) {
        self = switch state {
        case .healthy: .healthy
        case .offline: .offline
        case .degraded: .degraded
        case .recovering: .recovering
        case .serverTrouble: .serverTrouble
        case .rateLimited: .rateLimited
        case .quotaSuspected: .quotaSuspected
        case .quotaExhausted: .quotaExhausted
        case .authFailed: .authFailed
        case .configError: .configError
        }
    }

    /// The failure belongs to the config, not to the network (PLAN 5.4): the online list is
    /// walked for it, and the settings screen points at the config.
    public var belongsToConfig: Bool {
        switch self {
        case .rateLimited, .quotaSuspected, .quotaExhausted, .authFailed, .configError,
             .secretsUnavailable, .missingKey, .unusable: true
        case .healthy, .offline, .degraded, .recovering, .serverTrouble: false
        }
    }
}

/// One config as the scheduler sees it now.
public struct ConfigLinkStatus: Sendable, Equatable {
    public var configID: String
    public var state: LinkState
    /// `rateLimited`: listening-clock seconds until the next probe may go; nil otherwise.
    public var retryInSeconds: TimeInterval?

    public init(configID: String, state: LinkState, retryInSeconds: TimeInterval? = nil) {
        self.configID = configID
        self.state = state
        self.retryInSeconds = retryInSeconds
    }
}

/// Why no cloud audio can come for playback, whatever the network does.
public enum CloudUnavailableReason: String, Sendable, Hashable, Codable, CaseIterable {
    /// No cloud config is set up (PLAN 6.11 "first run without a cloud config").
    case noConfig
    /// Every enabled config is out for a reason of its own, or none is enabled.
    case noUsableConfig
    /// The listener chose the on-device voice (`VoicePreference.onDevice`).
    case onDeviceVoiceChosen
    /// The audio store cannot take a piece (a full disk, an index that refuses): a
    /// response is paid for before it can be stored, so nothing is bought until a check
    /// that costs no characters finds the store writable again. The UI can say storage is
    /// full.
    case audioStoreUnavailable
}

/// What playback can expect from the cloud. It decides how the coordinator treats an empty
/// buffer: wait (with the grace setting) or speak with the on-device voice at once.
public enum CloudOutlook: Sendable, Hashable {
    /// Cloud audio is being asked for, or will be as soon as the link or a config's wait
    /// allows: an empty buffer is "waiting for network", the grace setting applies (PLAN
    /// 6.7 "缓冲用尽时"; a command's or the buffer's, decision 84) while the cloud can play
    /// (`cloudCanPlay()`); while it can't, the on-device voice reads at once unless the
    /// setting is "never".
    case expected
    /// Nothing will come for playback: the on-device voice speaks at once, without the grace.
    case unavailable(CloudUnavailableReason)
}

/// The cloud side of playback for the UI and the coordinator: which config plays, how it
/// and every other config stand, and what playback can expect. Sent as
/// `SchedulerEvent.link` whenever any field changes.
public struct LinkStatus: Sendable, Equatable {
    /// The config playback buys from now; nil when none is usable or the on-device voice
    /// was chosen.
    public var activeConfigID: String?
    public var activeVoice: VoiceFingerprint?
    /// The state of the active config (`CloudGate.state(for:now:)`), or of the top enabled
    /// config while none is active.
    public var state: LinkState?
    /// Every config, in the user's order.
    public var configs: [ConfigLinkStatus]
    public var outlook: CloudOutlook
    /// Why iOS refuses the network, when it says so (PLAN 6.7 rule 1: the UI says so and
    /// links to Settings).
    public var networkUnavailableReason: NetworkUnavailableReason?
    /// Counted characters lost in the rolling hour, device-wide ("已发送未收到音频",
    /// `CloudGate.lostInWindow`).
    public var lostInLastHour: Int
    /// The network path as the scheduler last heard it, as Play First reads it (design-3
    /// §6.3, §7.3): `.unproven` before the first report, while a re-created monitor has not
    /// reported, and for a path the scheduler's gate treats as unproven (the simulator's
    /// "no path", `CloudGate.Policy.treatNoPathAsDegraded`); `.satelliteOnly` for an
    /// ultra-constrained path, on which nothing is sent, not even a check.
    public var path: CloudPlayability.Path
    /// A reachability check failed in the current `degraded` stretch of the shown config's
    /// host (`state`): the "bad signal in the national park" case, in which the cloud
    /// counts as unable to play (design-3 §7.3). False outside `degraded`.
    public var failedCheckInDegraded: Bool
    /// The shown config is `rateLimited` and its wait (`ConfigLinkStatus.retryInSeconds`)
    /// is longer than the audio the scheduler has stored ahead of the playhead, or of an
    /// unknown length (PLAN 6.7: then the cloud can't play). False outside `rateLimited`.
    public var rateLimitOutlastsBuffer: Bool
    /// The `ListeningDemand.voiceSwitch` the active config was chosen under: a status with
    /// the latest switch's number is the scheduler's answer to that switch.
    public var voiceSwitch: UInt64

    public init(
        activeConfigID: String? = nil, activeVoice: VoiceFingerprint? = nil, state: LinkState? = nil,
        configs: [ConfigLinkStatus] = [], outlook: CloudOutlook, networkUnavailableReason: NetworkUnavailableReason? = nil,
        lostInLastHour: Int = 0, path: CloudPlayability.Path = .unproven, failedCheckInDegraded: Bool = false,
        rateLimitOutlastsBuffer: Bool = false, voiceSwitch: UInt64 = 0
    ) {
        self.voiceSwitch = voiceSwitch
        self.activeConfigID = activeConfigID
        self.activeVoice = activeVoice
        self.state = state
        self.configs = configs
        self.outlook = outlook
        self.networkUnavailableReason = networkUnavailableReason
        self.lostInLastHour = lostInLastHour
        self.path = path
        self.failedCheckInDegraded = failedCheckInDegraded
        self.rateLimitOutlastsBuffer = rateLimitOutlastsBuffer
    }

    /// Before the scheduler has looked at any config.
    public static let initial = LinkStatus(outlook: .unavailable(.noConfig))

    /// Rule 1's guard against a stale report, after a suspension: the path is unproven
    /// again, and what it said no longer holds (an `offline` state, a failed check in
    /// `degraded`). The coordinator applies it to its copy on the first event after a
    /// suspension, and the scheduler to the status it last sent when it re-creates its path
    /// monitor, so the status after the new monitor's first report always goes out, also
    /// when it says "no path" again (owner, 2026-12-08).
    public mutating func forgetPath() {
        path = .unproven
        if state == .offline { state = nil }
        failedCheckInDegraded = false
    }

    /// Whether current audio can come from the cloud now, from this status alone
    /// (`CloudPlayability(link:hasConsent:)`): what the coordinator passes to Play First.
    public func cloudCanPlay(hasConsent: Bool = true) -> Bool {
        CloudPlayability(link: self, hasConsent: hasConsent).cloudCanPlay
    }
}

extension CloudPlayability {
    /// Play First's input from the scheduler's `LinkStatus` alone (design-3 §7.3): its
    /// outlook, states, path, failed check in `degraded`, and its verdict on a rate-limit
    /// wait against the audio stored ahead (`rateLimitOutlastsBuffer`). Consent withdrawn
    /// reaches the scheduler as an empty roster (`.unavailable(.noConfig)`), so `hasConsent`
    /// is true unless the caller knows better.
    public init(link: LinkStatus, hasConsent: Bool = true) {
        var hasUsableConfig = true
        var storeAvailable = true
        if case .unavailable(let reason) = link.outlook {
            switch reason {
            case .noConfig, .noUsableConfig: hasUsableConfig = false
            case .audioStoreUnavailable: storeAvailable = false
            case .onDeviceVoiceChosen: break
            }
        }
        self.init(
            path: link.path, hasConsent: hasConsent, hasUsableConfig: hasUsableConfig, storeAvailable: storeAvailable,
            activeState: link.state, failedCheckInDegraded: link.failedCheckInDegraded,
            rateLimitOutlastsBuffer: link.rateLimitOutlastsBuffer, configStates: link.configs.map(\.state))
    }
}
