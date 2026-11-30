import Foundation
import ListeningContracts
import TTSConfig
import TTSControl

/// For the loopback tests only: where the built request really goes. `AzureRequestBuilder`
/// produces https URLs on Azure speech hosts and nothing else, so a test server on
/// 127.0.0.1 is reached by rewriting scheme, host and port after the request was built.
/// There is no public way to set one, and tests use made-up keys only.
struct EndpointOverride: Sendable, Equatable {
    var scheme: String
    var host: String
    var port: Int

    func applied(to request: URLRequest) -> URLRequest {
        guard let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return request
        }
        components.scheme = scheme
        components.host = host
        components.port = port
        var request = request
        request.url = components.url
        return request
    }
}

/// What `RequestFactory` asks before it builds a request with a key, and tells about each
/// keyless check. Only the DEBUG `AzureSpendGuard` conforms: a Release build has no
/// conformer, and every provider passes nil.
protocol RequestBudget: Sendable {
    /// Before a keyed request is built, with the characters Azure would bill for it (0 for
    /// the voice list). False: it is not built, and ends as `LocalRequestFailure.spendGuard`.
    func admitKeyedRequest(billedCharacters: Int) -> Bool
    /// A request that was admitted was not built after all.
    func returnKeyedRequest(billedCharacters: Int)
    /// A keyless check was built. Never refused.
    func noteKeylessCheck()
}

/// Builds the HTTP requests of the cloud voice: the text of a piece (`text`), the sample
/// of the setup and the voice editor (`sample`), the keyed voice list (`voiceList`) and the
/// keyless check (`check`). Called by `AzureSpeechClient` and `AzureOneOffClient` at send
/// time; nothing it returns is kept after the task was created.
///
/// It is the one place a request with a key is built (design-2 §2.5): the DEBUG spend
/// guard is asked here, before the key goes into a request, and a refused request is never
/// built.
enum RequestFactory {
    enum Text {
        case ready(URLRequest)
        case failed(LocalRequestFailure)
    }

    /// `Accept-Language` of every request, whatever the device is set to.
    static let neutralLanguage = "en"

    /// The guard every provider without one of its own asks: the one the app installed,
    /// in a DEBUG build; none in a Release build.
    static func installedBudget() -> (any RequestBudget)? {
        #if DEBUG
        AzureSpendGuard.installed
        #else
        nil
        #endif
    }

    /// The POST of one piece. The key is read here, goes into the request's header and
    /// nowhere else; a failure names its kind and carries nothing of the key or the text.
    static func text(
        _ request: SynthesisRequest, secrets: any SecretStore, endpoint: EndpointOverride?,
        budget: (any RequestBudget)? = nil
    ) -> Text {
        guard request.hostMatchesSession else { return .failed(.configUnusable) }
        return keyedText(
            request.text, config: request.config, secret: request.secret, secrets: secrets,
            allowance: request.network, idleSeconds: request.timeouts.idleSeconds, endpoint: endpoint, budget: budget)
    }

    /// The POST of a sample (design-2 §7.5): a text request outside the scheduler, built
    /// and guarded exactly as a piece is.
    static func sample(
        text: String, config: AzureVoiceConfig, secret: SecretReference, secrets: any SecretStore,
        timeoutSeconds: TimeInterval, endpoint: EndpointOverride?, budget: (any RequestBudget)?
    ) -> Text {
        keyedText(
            text, config: config, secret: secret, secrets: secrets, allowance: .unrestricted,
            idleSeconds: timeoutSeconds, endpoint: endpoint, budget: budget)
    }

    /// The GET of the region's voice list with the key (design-2 §7.4: setup, Refresh,
    /// `-HBVerifyVoices`). It bills no characters but is a keyed request: the guard counts
    /// it. Fails with `configUnusable` when `host` is not a speech host of the service.
    static func voiceList(
        host: String, secret: SecretReference, secrets: any SecretStore, timeoutSeconds: TimeInterval,
        endpoint: EndpointOverride?, budget: (any RequestBudget)?
    ) -> Text {
        guard let region = AzureVoiceConfig.region(fromHost: host.lowercased()) else { return .failed(.configUnusable) }
        let key: String
        switch readKey(secret, from: secrets) {
        case .key(let stored): key = stored
        case .failed(let failure): return .failed(failure)
        }
        let config = AzureVoiceConfig(host: host, region: region, voice: "")
        guard budget?.admitKeyedRequest(billedCharacters: 0) ?? true else { return .failed(.spendGuard) }
        guard let urlRequest = try? AzureRequestBuilder.voicesListRequest(config: config, secret: key) else {
            budget?.returnKeyedRequest(billedCharacters: 0)
            return .failed(.configUnusable)
        }
        return .ready(finished(urlRequest, allowance: .unrestricted, idleSeconds: timeoutSeconds, endpoint: endpoint))
    }

    /// The GET of a reachability check: no key, no body. Nil when `host` is not a speech
    /// host of the service (the same test `AzureRequestBuilder` applies before it sends a key).
    static func check(
        host: HostKey, timeoutSeconds: TimeInterval, endpoint: EndpointOverride?, budget: (any RequestBudget)? = nil
    ) -> URLRequest? {
        guard AzureVoiceConfig.region(fromHost: host.host) != nil else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host.host
        // PLAN 6.7 rule 2: the voice list, asked without a key.
        components.path = AzureRequestBuilder.voicesListPath
        guard let url = components.url else { return nil }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "GET"
        urlRequest.setValue(AzureRequestBuilder.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        budget?.noteKeylessCheck()
        // A check carries no allowance. The timeout is a backstop only: the check's deadline
        // is `ProbeTransfer`'s own timer.
        return finished(urlRequest, allowance: .unrestricted, idleSeconds: timeoutSeconds, endpoint: endpoint)
    }

    // MARK: - Shared steps

    /// A POST of `text` with the key of `secret`. The order is the guard's rule: everything
    /// that can fail without sending is checked first, then the guard is asked, and only an
    /// admitted request is built.
    private static func keyedText(
        _ text: String, config: AzureVoiceConfig, secret: SecretReference, secrets: any SecretStore,
        allowance: NetworkAllowance, idleSeconds: TimeInterval, endpoint: EndpointOverride?,
        budget: (any RequestBudget)?
    ) -> Text {
        let key: String
        switch readKey(secret, from: secrets) {
        case .key(let stored): key = stored
        case .failed(let failure): return .failed(failure)
        }
        guard SSMLBuilder.hasSpeakableContent(text) else { return .failed(.nothingToSay) }
        guard AzureVoiceConfig.region(fromHost: config.host.lowercased()) != nil else { return .failed(.configUnusable) }
        let billed = BillableCounter.count(text: text, config: config)
        guard budget?.admitKeyedRequest(billedCharacters: billed) ?? true else { return .failed(.spendGuard) }
        let urlRequest: URLRequest
        do {
            urlRequest = try AzureRequestBuilder.makeRequest(text: text, config: config, secret: key)
        } catch {
            budget?.returnKeyedRequest(billedCharacters: billed)
            switch error {
            case .invalidHost, .invalidSecret: return .failed(.configUnusable)
            case .noSpeakableContent: return .failed(.nothingToSay)
            }
        }
        return .ready(finished(urlRequest, allowance: allowance, idleSeconds: idleSeconds, endpoint: endpoint))
    }

    private enum KeyRead {
        case key(String)
        case failed(LocalRequestFailure)
    }

    /// The primary key stored for `secret`: `configUnusable` when there is none,
    /// `secretStoreUnavailable` when the store cannot be read.
    private static func readKey(_ secret: SecretReference, from secrets: any SecretStore) -> KeyRead {
        do {
            guard let stored = try secrets.secrets(for: secret)?.primary else { return .failed(.configUnusable) }
            return .key(stored)
        } catch {
            return .failed(.secretStoreUnavailable)
        }
    }

    /// What every request has in common.
    ///
    /// The allowance is written on every request, also an unrestricted one. Measured on the
    /// loopback server: URLSession keeps separate connections for requests that set these
    /// properties and requests that never touched them, even when the values are the
    /// defaults. Written the same way on both, the text request after a check with an
    /// unrestricted allowance reuses the connection the check opened (PLAN 6.7 rule 2).
    private static func finished(
        _ request: URLRequest, allowance: NetworkAllowance, idleSeconds: TimeInterval, endpoint: EndpointOverride?
    ) -> URLRequest {
        var request = request
        // PLAN 6.7 rule 1: Low Data Mode and Wi-Fi-only are enforced on the request, which
        // then fails locally (-1009) and sends nothing.
        request.allowsCellularAccess = allowance.allowsCellular
        request.allowsExpensiveNetworkAccess = allowance.allowsExpensive
        request.allowsConstrainedNetworkAccess = allowance.allowsConstrained
        // design-3 §6.3: satellite is never used (HereBook does not opt in).
        request.allowsUltraConstrainedNetworkAccess = false
        // The idle timeout. There is no total one (rule 5).
        request.timeoutInterval = idleSeconds
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        // URLSession would send the device's language list. The service has no use for it,
        // and `ServerHintParser` reads error bodies in English.
        request.setValue(neutralLanguage, forHTTPHeaderField: "Accept-Language")
        return endpoint?.applied(to: request) ?? request
    }
}
