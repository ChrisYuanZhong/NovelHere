import Foundation

public enum AzureRequestError: Error, Equatable, Sendable {
    /// The config's host is not an Azure speech host; the key must never be sent elsewhere.
    case invalidHost
    /// Empty key, or one with control characters in it.
    case invalidSecret
    /// Nothing in the text has a letter or digit; such a request is never sent.
    case noSpeakableContent
}

/// Builds the HTTP requests of the native Azure provider. Pure: no networking here.
public enum AzureRequestBuilder {
    public static let defaultUserAgent = "NovelHere"
    static let synthesisPath = "/cognitiveservices/v1"
    /// The region's voice list: with the key for the picker (`voicesListRequest`), without
    /// one as the reachability check of PLAN 6.7 rule 2 (AzureTTS builds that request).
    public static let voicesListPath = "/cognitiveservices/voices/list"

    public static func makeRequest(
        text: String, config: AzureVoiceConfig, secret: String
    ) throws(AzureRequestError) -> URLRequest {
        guard SSMLBuilder.hasSpeakableContent(text) else { throw .noSpeakableContent }
        var request = try baseRequest(path: synthesisPath, config: config, secret: secret)
        request.httpMethod = "POST"
        request.setValue("application/ssml+xml", forHTTPHeaderField: "Content-Type")
        request.setValue(
            headerSafe(config.outputFormat).nonEmpty ?? AzureVoiceConfig.defaultOutputFormat,
            forHTTPHeaderField: "X-Microsoft-OutputFormat")
        request.httpBody = Data(SSMLBuilder().ssml(for: text, config: config).utf8)
        return request
    }

    /// GET of the region's voice list, for the picker and for validating a key.
    public static func voicesListRequest(
        config: AzureVoiceConfig, secret: String
    ) throws(AzureRequestError) -> URLRequest {
        var request = try baseRequest(path: voicesListPath, config: config, secret: secret)
        request.httpMethod = "GET"
        return request
    }

    private static func baseRequest(
        path: String, config: AzureVoiceConfig, secret: String
    ) throws(AzureRequestError) -> URLRequest {
        let host = config.host.lowercased()
        guard AzureVoiceConfig.region(fromHost: host) != nil else { throw .invalidHost }
        let key = secret.trimmed
        guard !key.isEmpty, key == headerSafe(key) else { throw .invalidSecret }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = path
        guard let url = components.url else { throw .invalidHost }
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
        request.setValue(
            config.userAgent.map(headerSafe)?.nonEmpty ?? defaultUserAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    /// Header values come from stored rows (an earlier build's import kept a file's own
    /// User-Agent) and the user: drop anything that could break out of a header.
    private static func headerSafe(_ value: String) -> String {
        String(String.UnicodeScalarView(value.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F })).trimmed
    }
}
