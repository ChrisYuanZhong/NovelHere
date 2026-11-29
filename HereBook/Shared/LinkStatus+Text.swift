import Foundation
import ListeningContracts
import ListeningShared

// The cloud side of playback in a few words, the same in 听书, the mini player and a config's
// row (PLAN 6.7 states, PLAN 10 "current voice and health"), and when the retry tap helps.
extension LinkState {
    var statusText: String {
        switch self {
        // Also the state of a config never tried, so it claims no request that was made.
        case .healthy: String(localized: "Ready")
        case .offline: String(localized: "Offline")
        case .degraded: String(localized: "Weak connection")
        case .recovering: String(localized: "Reconnecting")
        case .serverTrouble: String(localized: "Service having trouble")
        case .rateLimited: String(localized: "Too many requests")
        case .quotaSuspected: String(localized: "Quota may be used up")
        case .quotaExhausted: String(localized: "Quota used up")
        case .authFailed: String(localized: "Key rejected")
        case .configError: String(localized: "Configuration error")
        case .secretsUnavailable: String(localized: "Key readable after unlock")
        case .missingKey: String(localized: "No key")
        case .unusable: String(localized: "Not in use")
        }
    }
}

extension CloudUnavailableReason {
    var statusText: String {
        switch self {
        case .noConfig: String(localized: "No cloud voice set up")
        case .noUsableConfig: String(localized: "No cloud voice available")
        case .onDeviceVoiceChosen: String(localized: "On-device voice chosen")
        case .audioStoreUnavailable: String(localized: "Storage full")
        }
    }
}

extension LinkStatus {
    /// - Parameters:
    ///   - awaitingConsent: configs are set up and the user has not agreed to the cloud yet
    ///     (`AppModel.needsCloudConsent`); the scheduler then holds none, and "no cloud voice
    ///     set up" would be wrong.
    ///   - hasConfigs: configs are stored. Without the consent the scheduler holds none even
    ///     when they are all switched off, so its "no config" means none can be used.
    func statusText(awaitingConsent: Bool, hasConfigs: Bool) -> String {
        if awaitingConsent { return String(localized: "Cloud voice off until you agree") }
        switch outlook {
        case .unavailable(.noConfig) where hasConfigs: return CloudUnavailableReason.noUsableConfig.statusText
        case .unavailable(let reason): return reason.statusText
        case .expected: return state?.statusText ?? String(localized: "Cloud voice")
        }
    }

    /// Whether the retry tap (`HereBookServices.retryCloud()`) can help: it makes the
    /// scheduler check the link at once (and grants rule 4's one early attempt), re-reads a
    /// key held before the first unlock and re-checks a full store (PLAN 6.7 "when it makes
    /// sense"). Only where the cloud is wanted and something stands in its way.
    func offersRetry(awaitingConsent: Bool) -> Bool {
        guard !awaitingConsent else { return false }
        switch outlook {
        case .unavailable(.noConfig), .unavailable(.onDeviceVoiceChosen):
            return false
        case .unavailable(.audioStoreUnavailable):
            return true
        case .unavailable(.noUsableConfig), .expected:
            switch state {
            case .offline?, .degraded?, .serverTrouble?, .rateLimited?, .quotaSuspected?, .quotaExhausted?,
                 .authFailed?, .configError?, .secretsUnavailable?:
                return true
            case .healthy?, .recovering?, .missingKey?, .unusable?, nil:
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
        case .cellularDenied: String(localized: "Cellular data is turned off for HereBook.")
        case .wifiDenied: String(localized: "Wireless data is turned off for HereBook.")
        case .localNetworkDenied, .vpnInactive, .requestForbidsCellular, .requestForbidsExpensive,
             .requestForbidsConstrained: nil
        }
    }
}
