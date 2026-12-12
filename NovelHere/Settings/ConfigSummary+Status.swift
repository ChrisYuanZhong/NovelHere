import Foundation
import Listening
import ListeningShared
import TTSConfig

// How a config stands, in plain words, for its row and its detail (PLAN 5.4: each config
// is shown with its state; PLAN 6.7 for the states themselves, worded in Shared).
extension ConfigSummary {
    /// What keeps the config from ever being used as it is: a shape v1 cannot use, or no
    /// key. Shown with a warning sign.
    var warning: String? {
        if let unsupportedReason { return unsupportedReason.text }
        if !hasKey { return AzureSetupText.noKey }
        return nil
    }

    /// The config's state when the listener can act on it (a key, a quota, the setup);
    /// nil when the warning says it all, when nothing is wrong (`healthy` is also the state
    /// of a config never tried, so "Connected" would claim a request that was not made),
    /// while the network is only having trouble, which NovelHere retries itself and which
    /// ends on its own (decision 55), or before the scheduler has looked at it.
    /// - Parameter hasCloudConsent: without the consent the scheduler holds no config, so
    ///   its state would read as missing; the consent is what is missing.
    func statusText(hasCloudConsent: Bool) -> String? {
        if warning != nil { return nil }
        if !isEnabled { return String(localized: "Off") }
        if !hasCloudConsent { return String(localized: "Server voice off until you agree") }
        // A server added without a key that now refuses as if it needs one: there is no
        // key to reject.
        if link?.state == .authFailed, openAICompatible?.usesKey == false {
            return String(localized: "Server needs an API key", comment: "A voice's status: an OpenAI-compatible server added without an API key now refuses requests without one.")
        }
        return link?.state.attentionText
    }
}
