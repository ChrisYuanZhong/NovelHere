import Foundation

/// Reads a stored cloud config: the JSON of a `ttsConfig` row, in the "JxdAdvCustomTTS"
/// custom-TTS config format. Every row is in it: those Add Voice writes
/// (`AzureVoiceConfig.makeStoredJSON`), and those that earlier builds imported from
/// user-exported config files, kept in the file's own shape (decision 87: no migration).
/// There is no official schema: this is written from the fields seen in user-exported
/// files, and is tolerant about value types. Frozen: what it accepts and returns decides how
/// the rows on the owner's phone play (their `VoiceFingerprint` and request size), so a
/// change here is a change to stored data.
///
/// Fields relied on (observed 2026-11): `_ClassName`, `maxWordCount`, `ratePercent`,
/// `loginUrl`, `voiceList[{name, display}]`, `httpConfigs.headers`, and per step in
/// `ttsHandles`: `url`, `method` (0 POST, 1 GET) or the older `forGetMethod`,
/// `requestByWebView`, `parser.playData`, `params`, `httpConfigs.customFormatParams`
/// ("params[name]" = that param is the raw body) and `httpConfigs.headers` (which win over
/// the config-level ones). Everything else is kept in the row untouched and ignored, the
/// placeholders an import put where a secret was among it (`{{NOVELHERE_SECRET}}`): requests
/// take the key from the Keychain.
///
/// Checks run in a fixed order and the first failure is the reported reason: class name,
/// steps, login, web view, URL scheme, host, endpoint, method, parser, body param, script,
/// SSML template.
public enum StoredConfigReader {
    public static let className = "JxdAdvCustomTTS"

    /// What a stored config is.
    public enum Kind: Sendable, Equatable {
        case azure(AzureVoiceConfig)
        /// A voice of an OpenAI-compatible server (decision 96), in NovelHere's own format.
        case openAICompatible(OpenAICompatibleVoiceConfig)
        /// A config an earlier build imported that the native provider cannot use: listed
        /// ("暂不支持", PLAN 5.2) with Remove.
        case unsupported(UnsupportedReason)
    }

    /// Decides what a stored config is.
    public static func classify(_ json: JSONValue) -> Kind {
        if json["_ClassName"]?.stringValue == OpenAICompatibleVoiceConfig.className {
            do {
                return .openAICompatible(try OpenAICompatibleVoiceConfig.read(from: json))
            } catch {
                return .unsupported(error)
            }
        }
        do {
            return .azure(try azureConfig(from: json))
        } catch {
            return .unsupported(error)
        }
    }

    // MARK: - Azure shape

    static func azureConfig(from json: JSONValue) throws(UnsupportedReason) -> AzureVoiceConfig {
        guard let root = json.objectValue else { throw .malformed("config is not an object") }
        guard root["_ClassName"]?.stringValue == className else { throw .wrongClassName }
        guard let handles = root["ttsHandles"]?.arrayValue, !handles.isEmpty else {
            throw .malformed("ttsHandles missing or empty")
        }
        guard handles.count == 1 else { throw .multipleSteps }
        guard let step = handles[0].objectValue else { throw .malformed("ttsHandles[0] is not an object") }

        if isNonEmpty(root["loginUrl"]) || isNonEmpty(step["loginUrl"]) { throw .loginRequired }
        if root["requestByWebView"]?.looseBool == true || step["requestByWebView"]?.looseBool == true {
            throw .webView
        }

        guard let urlText = step["url"]?.stringValue?.trimmed.nonEmpty,
              let url = URLComponents(string: urlText),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased().nonEmpty else {
            throw .malformed("url missing or invalid")
        }
        guard scheme == "https" else { throw .nonHTTPS }
        guard let region = AzureVoiceConfig.region(fromHost: host) else { throw .notAzureHost }
        let pathOK = url.path == AzureRequestBuilder.synthesisPath || url.path == AzureRequestBuilder.synthesisPath + "/"
        guard pathOK, url.port == nil || url.port == 443, (url.query ?? "").isEmpty, url.fragment == nil,
              url.user == nil, url.password == nil else {
            throw .notAzureEndpoint
        }

        if isGET(step) { throw .notPOST }

        if let parser = step["parser"], parser != .null {
            guard let members = parser.objectValue else { throw .parserNotDirectAudio }
            if let playData = members["playData"], playData.looseString?.trimmed != "ResponseData" {
                throw .parserNotDirectAudio
            }
        }

        let body = try bodyTemplate(step: step, root: root)
        var wrapperFormat: String?
        if let script = body.script {
            guard let sanitizer = DynScript.recognize(script) else { throw .unrecognizedDynScript }
            wrapperFormat = sanitizer.wrapperFormat
        }
        let template = try SSMLTemplate.parse(body.template, wrapperFormat: wrapperFormat)

        let choices = voiceChoices(root["voiceList"])
        let voice: String
        switch template.voice {
        case let .literal(name): voice = name
        case .placeholder:
            guard let first = choices.first else { throw .malformed("%@voiceName& without a voiceList") }
            voice = first.name
        }

        var merged = headers(of: json)
        merged.merge(headers(of: handles[0])) { _, step in step }
        return AzureVoiceConfig(
            host: host,
            region: region,
            voice: voice,
            voiceChoices: choices,
            language: template.language,
            style: template.style,
            styleDegree: template.styleDegree,
            role: template.role,
            speakingLanguage: template.speakingLanguage,
            pitch: template.pitch,
            serverRate: template.rate,
            outputFormat: merged["x-microsoft-outputformat"]?.looseString ?? "",
            userAgent: merged["user-agent"]?.looseString,
            maxRequestCharacters: maxRequestCharacters(root["maxWordCount"]),
            legacyRatePercent: root["ratePercent"]?.looseDouble
        )
    }

    // MARK: - Pieces

    /// The request body of a step: an "@dyn:" script, if any, and the SSML template.
    struct BodyTemplate: Equatable {
        var script: String?
        var template: String
    }

    /// Finds the param that is the raw request body and splits it into script and template.
    static func bodyTemplate(
        step: [String: JSONValue], root: [String: JSONValue]
    ) throws(UnsupportedReason) -> BodyTemplate {
        guard let params = step["params"]?.objectValue, !params.isEmpty else {
            throw .malformed("params missing or empty")
        }
        let named = (step["httpConfigs"]?["customFormatParams"] ?? root["httpConfigs"]?["customFormatParams"])?
            .stringValue?.trimmed.nonEmpty
        let name: String
        if let named {
            guard named.hasPrefix("params["), named.hasSuffix("]") else {
                throw .malformed("customFormatParams is not params[name]")
            }
            name = String(named.dropFirst("params[".count).dropLast())
        } else if params.count == 1, let only = params.keys.first {
            name = only
        } else {
            throw .malformed("cannot tell which param is the request body")
        }
        guard let value = params[name] else { throw .malformed("body param \(name) missing") }

        switch value {
        case let .string(template):
            if DynScript.isScript(template) { throw .unrecognizedDynScript }
            return BodyTemplate(script: nil, template: template)
        case let .array(items):
            let texts = items.compactMap(\.stringValue)
            guard texts.count == items.count, !texts.isEmpty else {
                throw .malformed("body param is not a string or an array of strings")
            }
            if texts.count == 1 {
                if DynScript.isScript(texts[0]) { throw .unrecognizedDynScript }
                return BodyTemplate(script: nil, template: texts[0])
            }
            guard texts.count == 2, DynScript.isScript(texts[0]), !DynScript.isScript(texts[1]) else {
                throw .unrecognizedDynScript
            }
            return BodyTemplate(script: texts[0], template: texts[1])
        default:
            throw .malformed("body param is not a string or an array of strings")
        }
    }

    /// `httpConfigs.headers` of a config or step object, keyed by lowercased, trimmed name.
    static func headers(of object: JSONValue?) -> [String: JSONValue] {
        guard let headers = object?[path: ["httpConfigs", "headers"]]?.objectValue else { return [:] }
        var result: [String: JSONValue] = [:]
        for key in headers.keys.sorted() { result[normalizedName(key)] = headers[key] }
        return result
    }

    /// A header name as `headers(of:)` keys it: without surrounding white space, lowercased.
    static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// `method` (0 = POST, 1 = GET, or the words) wins over the older `forGetMethod` (1 = GET).
    static func isGET(_ step: [String: JSONValue]) -> Bool {
        if let method = step["method"], method != .null {
            if let word = method.stringValue?.trimmed.lowercased(), word == "get" || word == "post" {
                return word == "get"
            }
            if let number = method.looseInt { return number == 1 }
        }
        return step["forGetMethod"]?.looseBool ?? false
    }

    static func maxRequestCharacters(_ value: JSONValue?) -> Int {
        guard let number = value?.looseDouble, number >= 1 else {
            return AzureVoiceConfig.defaultMaxRequestCharacters
        }
        return AzureVoiceConfig.clampedRequestCharacters(Int(min(number, 1_000_000)))
    }

    static func voiceChoices(_ value: JSONValue?) -> [AzureVoiceConfig.VoiceChoice] {
        (value?.arrayValue ?? []).compactMap { entry in
            if let name = entry.stringValue?.trimmed.nonEmpty { return .init(name: name) }
            guard let name = entry["name"]?.looseString?.trimmed.nonEmpty else { return nil }
            return .init(name: name, display: entry["display"]?.looseString?.trimmed.nonEmpty)
        }
    }

    private static func isNonEmpty(_ value: JSONValue?) -> Bool {
        value?.looseString?.trimmed.isEmpty == false
    }
}
