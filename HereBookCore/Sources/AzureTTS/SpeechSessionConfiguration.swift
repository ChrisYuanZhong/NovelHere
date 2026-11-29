import Foundation

/// The configuration of every URLSession of the cloud voice. Each line is an invariant of
/// `CloudSpeechProvider`: the task metrics must describe the network and nothing else, and
/// nothing may be sent that the request did not ask for.
///
/// Used by `SessionRegistry` for each session it creates.
enum SpeechSessionConfiguration {
    /// A response that keeps delivering is never cut off (PLAN 6.7 rule 5): the only limit
    /// on a request is its idle timeout, which each `URLRequest` carries itself.
    static let resourceTimeoutSeconds: TimeInterval = 7 * 24 * 3_600

    static func make() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        // No cookies and no stored credentials: nothing but the request's own headers
        // identifies anything.
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        // An ephemeral configuration still has a memory cache. With a cache the metrics gain
        // a lookup transaction that looks like a send, and an answer could come from it.
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // A request with no path fails at once with -1009 instead of waiting (rule 1).
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForResource = resourceTimeoutSeconds
        #if os(iOS)
        // PLAN 6.7: Multipath TCP is not used in v1.
        configuration.multipathServiceType = .none
        #endif
        return configuration
    }
}
