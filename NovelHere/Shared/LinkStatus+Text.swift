import Foundation
import ListeningContracts
import ListeningShared

// The cloud side of playback in a few words, the same in 听书, the full player and a config's
// row (PLAN 6.7 states, PLAN 10 "current voice and health"), and when the retry tap helps.
//
// Only what the listener can act on is shown (decision 55): a key, a quota, a config, the
// iPhone's lock, the storage, the consent. The network states (`offline`, `degraded`,
// `recovering`, `serverTrouble`, `rateLimited`) are not: NovelHere retries them itself and
// they end on their own. `degraded` ends only with the next text request, which a paused
// player never sends, so "Weak connection" stayed up on a good network and the retry tap
// seemed to do nothing.
extension LinkState {
    /// The state in a few words when the listener can do something about it; nil for the
    /// network states, for `healthy` (also a config never tried) and for `unusable` (a
    /// config switched off, which its row already says).
    var attentionText: String? {
        switch self {
        case .quotaSuspected: String(localized: "Quota may be used up")
        case .quotaExhausted: String(localized: "Quota used up")
        case .authFailed: String(localized: "Key rejected")
        case .configError: String(localized: "Voice settings error")
        case .secretsUnavailable: String(localized: "Key readable after unlock")
        case .missingKey: String(localized: "No key")
        case .healthy, .offline, .degraded, .recovering, .serverTrouble, .rateLimited, .unusable: nil
        }
    }
}

extension CloudUnavailableReason {
    /// Nil for a choice rather than a problem: no cloud voice set up, or the on-device
    /// voice chosen (the voice row above says which voice reads).
    var attentionText: String? {
        switch self {
        case .noUsableConfig: String(localized: "No server voice available")
        case .audioStoreUnavailable: String(localized: "Storage full")
        case .noConfig, .onDeviceVoiceChosen: nil
        }
    }
}

extension LinkStatus {
    /// What the player's health row says, or nil when nothing the listener can act on
    /// stands in the cloud's way (the row is then not shown).
    /// - Parameters:
    ///   - awaitingConsent: configs are set up and the user has not agreed to the cloud yet
    ///     (`AppModel.needsCloudConsent`); the scheduler then holds none, and "no cloud voice
    ///     set up" would be wrong.
    ///   - hasConfigs: configs are stored. Without the consent the scheduler holds none even
    ///     when they are all switched off, so its "no config" means none can be used.
    func attentionText(awaitingConsent: Bool, hasConfigs: Bool) -> String? {
        if awaitingConsent { return String(localized: "Server voice off until you agree") }
        switch outlook {
        case .unavailable(.noConfig) where hasConfigs: return CloudUnavailableReason.noUsableConfig.attentionText
        case .unavailable(let reason): return reason.attentionText
        case .expected: return state?.attentionText
        }
    }

    /// Whether the retry tap (`NovelHereServices.retryCloud()`) can help: it makes the
    /// scheduler check the link at once, re-reads a key held before the first unlock and
    /// re-checks a full store (PLAN 6.7 "when it makes sense"). Only for a row that is
    /// shown, and not for a missing key, which only adding one fixes.
    func offersRetry(awaitingConsent: Bool) -> Bool {
        guard !awaitingConsent else { return false }
        switch outlook {
        case .unavailable(.noConfig), .unavailable(.onDeviceVoiceChosen):
            return false
        case .unavailable(.audioStoreUnavailable):
            return true
        case .unavailable(.noUsableConfig), .expected:
            switch state {
            case .quotaSuspected?, .quotaExhausted?, .authFailed?, .configError?, .secretsUnavailable?:
                return true
            case .healthy?, .offline?, .degraded?, .recovering?, .serverTrouble?, .rateLimited?, .missingKey?,
                 .unusable?, nil:
                return false
            }
        }
    }
}

extension NetworkUnavailableReason {
    /// A refusal the listener can change in the Settings app (PLAN 6.7 rule 1: say so and
    /// link there); nil for a request's own restriction (Wi-Fi only, Low Data Mode), which
    /// is the app's setting, not a refusal to explain.
    var settingsText: String? {
        switch self {
        case .cellularDenied: String(localized: "Cellular data is turned off for NovelHere.")
        case .wifiDenied: String(localized: "Wireless data is turned off for NovelHere.")
        case .localNetworkDenied: String(localized: "Local Network is turned off for NovelHere.")
        case .vpnInactive, .requestForbidsCellular, .requestForbidsExpensive, .requestForbidsConstrained: nil
        }
    }
}
