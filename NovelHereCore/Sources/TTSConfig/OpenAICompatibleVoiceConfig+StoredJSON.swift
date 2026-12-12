import CoreModel
import Foundation

/// The stored row of an OpenAI-compatible voice (decision 96): NovelHere's own format, not
/// the Azure rows' format (that format describes Azure's request; an OpenAI-compatible request is
/// fixed by the API and needs no template). `StoredConfigReader` tells it by its class name
/// before it tries the Azure shape, so no Azure row reads differently. It holds no key.
extension OpenAICompatibleVoiceConfig {
    public static let className = "NovelHereOpenAICompatible"
    /// The format's version; a later one is read as unsupported by this build.
    public static let storedVersion = 1

    /// The row Add Voice stores and the voice editor writes again on every save.
    public func makeStoredJSON(name: String, id: String) -> JSONValue {
        var root: [String: JSONValue] = [
            "_ClassName": .string(Self.className),
            "_TTSName": .string(name),
            "_TTSConfigID": .string(id),
            "version": .int(Int64(Self.storedVersion)),
            "baseURL": .string(baseURL),
            "model": .string(model),
            "voice": .string(voice),
            "usesKey": .bool(usesKey),
            "sendsSpeed": .bool(sendsSpeed),
            "responseTimeout": .double(responseTimeoutSeconds),
            "maxWordCount": .string(String(maxRequestCharacters)),
        ]
        if !voiceChoices.isEmpty {
            root["voiceList"] = .array(voiceChoices.map { ["name": .string($0.name), "display": .string($0.display)] })
        }
        if !extraFields.isEmpty { root["extraFields"] = .object(extraFields) }
        root["requestsAtOnce"] = maxRequestsAtOnce.map { .int(Int64($0)) } ?? .string("none")
        return .object(root)
    }

    /// The row's config; throws the reason it can't be used.
    static func read(from json: JSONValue) throws(UnsupportedReason) -> OpenAICompatibleVoiceConfig {
        guard let root = json.objectValue else { throw .malformed("config is not an object") }
        guard root["_ClassName"]?.stringValue == className else { throw .wrongClassName }
        guard let version = root["version"]?.looseInt, version >= 1, version <= storedVersion else {
            throw .malformed("unknown version")
        }
        guard let typed = root["baseURL"]?.stringValue, let baseURL = normalizedBaseURL(typed) else {
            throw .malformed("baseURL missing or invalid")
        }
        guard let model = root["model"]?.looseString?.trimmed.nonEmpty else { throw .malformed("model missing") }
        guard let voice = root["voice"]?.looseString?.trimmed.nonEmpty else { throw .malformed("voice missing") }
        let choices: [VoiceChoice] = (root["voiceList"]?.arrayValue ?? []).compactMap { entry in
            guard let name = entry["name"]?.looseString?.trimmed.nonEmpty else { return nil }
            return VoiceChoice(name: name, display: entry["display"]?.looseString)
        }
        return OpenAICompatibleVoiceConfig(
            baseURL: baseURL, model: model, voice: voice, voiceChoices: choices,
            usesKey: root["usesKey"]?.looseBool ?? false,
            sendsSpeed: root["sendsSpeed"].map(\.looseBool) ?? true,
            extraFields: root["extraFields"]?.objectValue ?? [:],
            responseTimeoutSeconds: root["responseTimeout"]?.looseDouble ?? defaultResponseTimeoutSeconds,
            maxRequestCharacters: root["maxWordCount"]?.looseDouble.map { Int(min(max($0, 1), 1_000_000)) }
                ?? defaultRequestCharacters,
            maxRequestsAtOnce: root["requestsAtOnce"].map { $0.looseInt } ?? defaultRequestsAtOnce)
    }
}

public enum OpenAICompatibleRequestError: Error, Equatable, Sendable {
    /// The base URL is not an http or https address.
    case invalidURL
    /// A key is needed and is empty, or has characters a header can't carry.
    case invalidSecret
    /// Nothing in the text has a letter or digit; such a request is never sent.
    case noSpeakableContent
}

/// Builds the HTTP requests of an OpenAI-compatible server (decision 96). Pure: no
/// networking here.
public enum OpenAICompatibleRequestBuilder {
    public static let userAgent = "NovelHere"

    /// The POST of one piece: JSON, the bearer key when there is one.
    public static func makeRequest(
        text: String, config: OpenAICompatibleVoiceConfig, secret: String?
    ) throws(OpenAICompatibleRequestError) -> URLRequest {
        guard SpeakableText.hasSpeakableContent(text) else { throw .noSpeakableContent }
        guard let url = config.speechURL else { throw .invalidURL }
        var request = try base(url: url, secret: secret)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = config.body(for: text).serialized()
        return request
    }

    /// The GET of `url` (the model list, the voice list), with the key when there is one.
    public static func listRequest(url: URL, secret: String?) throws(OpenAICompatibleRequestError) -> URLRequest {
        var request = try base(url: url, secret: secret)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private static func base(url: URL, secret: String?) throws(OpenAICompatibleRequestError) -> URLRequest {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host != nil else {
            throw .invalidURL
        }
        var request = URLRequest(url: url)
        if let secret {
            let key = secret.trimmed
            guard !key.isEmpty, key.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }) else {
                throw .invalidSecret
            }
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        }
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }
}

/// What a server's lists say (decision 96): the models of `GET /models` (the API's) and the
/// voices of `GET /audio/voices` (not the API's; Kokoro-FastAPI and others have it).
public enum OpenAICompatibleLists {
    /// The ids of `{"data": [{"id": …}]}`, in order; nil when the body is not such a list.
    public static func models(_ body: Data) -> [String]? {
        guard let json = try? JSONValue.parse(body), let data = json["data"]?.arrayValue else { return nil }
        return unique(data.compactMap { $0["id"]?.looseString?.trimmed.nonEmpty })
    }

    /// The voices of `{"voices": ["a", …]}`, `{"voices": [{"id"|"name"|"voice_id": …}]}`,
    /// `{"data": [...]}` or a bare array; nil when the body is none of them.
    public static func voices(_ body: Data) -> [OpenAICompatibleVoiceConfig.VoiceChoice]? {
        guard let json = try? JSONValue.parse(body) else { return nil }
        let items = json.arrayValue ?? json["voices"]?.arrayValue ?? json["data"]?.arrayValue
        guard let items else { return nil }
        var seen: Set<String> = []
        return items.compactMap { item -> OpenAICompatibleVoiceConfig.VoiceChoice? in
            let name = item.stringValue?.trimmed.nonEmpty
                ?? ["id", "voice_id", "name"].lazy.compactMap { item[$0]?.looseString?.trimmed.nonEmpty }.first
            guard let name, seen.insert(name).inserted else { return nil }
            let display = item["name"]?.looseString.flatMap { $0 == name ? nil : $0 }
            return OpenAICompatibleVoiceConfig.VoiceChoice(name: name, display: display)
        }
    }

    private static func unique(_ names: [String]) -> [String] {
        var seen: Set<String> = []
        return names.filter { seen.insert($0).inserted }
    }
}
