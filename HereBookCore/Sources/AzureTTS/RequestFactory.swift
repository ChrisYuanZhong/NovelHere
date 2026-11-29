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

/// Builds the two HTTP requests of the cloud voice. Called by `AzureSpeechClient` at send
/// time; nothing it returns is kept after the task was created.
enum RequestFactory {
    enum Text {
        case ready(URLRequest)
        case failed(LocalRequestFailure)
    }

    /// The path of the keyless check (PLAN 6.7 rule 2).
    static let checkPath = "/cognitiveservices/voices/list"
    /// `Accept-Language` of every request, whatever the device is set to.
    static let neutralLanguage = "en"

    /// The POST of one piece. The key is read here, goes into the request's header and
    /// nowhere else; a failure names its kind and carries nothing of the key or the text.
    static func text(_ request: SynthesisRequest, secrets: any SecretStore, endpoint: EndpointOverride?) -> Text {
        guard request.hostMatchesSession else { return .failed(.configUnusable) }
        let key: String
        do {
            guard let stored = try secrets.secrets(for: request.secret)?.primary else { return .failed(.configUnusable) }
            key = stored
        } catch {
            return .failed(.secretStoreUnavailable)
        }
        let urlRequest: URLRequest
        do {
            urlRequest = try AzureRequestBuilder.makeRequest(text: request.text, config: request.config, secret: key)
        } catch {
            switch error {
            case .invalidHost, .invalidSecret: return .failed(.configUnusable)
            case .noSpeakableContent: return .failed(.nothingToSay)
            }
        }
        return .ready(finished(
            urlRequest, allowance: request.network, idleSeconds: request.timeouts.idleSeconds, endpoint: endpoint))
    }

    /// The GET of a reachability check: no key, no body. Nil when `host` is not a speech
    /// host of the service (the same test `AzureRequestBuilder` applies before it sends a key).
    static func check(host: HostKey, timeoutSeconds: TimeInterval, endpoint: EndpointOverride?) -> URLRequest? {
        guard AzureVoiceConfig.region(fromHost: host.host) != nil else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host.host
        components.path = checkPath
        guard let url = components.url else { return nil }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "GET"
        urlRequest.setValue(AzureRequestBuilder.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        // A check carries no allowance. The timeout is a backstop only: the check's deadline
        // is `ProbeTransfer`'s own timer.
        return finished(urlRequest, allowance: .unrestricted, idleSeconds: timeoutSeconds, endpoint: endpoint)
    }

    /// What both requests have in common.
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
