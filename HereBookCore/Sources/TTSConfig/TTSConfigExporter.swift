import Foundation

/// Changes to apply to a config when exporting it. nil leaves a field as it was.
public struct ConfigEdits: Sendable, Equatable {
    public enum StyleEdit: Sendable, Equatable {
        case set(String)
        case remove
    }

    public var name: String?
    public var voice: String?
    public var style: StyleEdit?
    /// The `<lang xml:lang>` wrapper: `.set` a language, or `.remove` it (Automatic).
    public var speakingLanguage: StyleEdit?
    public var maxWordCount: Int?
    public var outputFormat: String?

    public init(
        name: String? = nil, voice: String? = nil, style: StyleEdit? = nil, speakingLanguage: StyleEdit? = nil,
        maxWordCount: Int? = nil, outputFormat: String? = nil
    ) {
        self.name = name
        self.voice = voice
        self.style = style
        self.speakingLanguage = speakingLanguage
        self.maxWordCount = maxWordCount
        self.outputFormat = outputFormat
    }
}

/// Re-emits stored configs in the format they were imported in. Fields HereBook does not
/// know are passed through untouched.
public enum TTSConfigExporter {
    /// One config as a JSON file. Without secrets the placeholders stay in place, which
    /// gives a copy that is safe to share.
    public static func export(
        storedJSON: JSONValue, secret: String?, extraSecrets: [JSONValue] = [], edits: ConfigEdits = ConfigEdits()
    ) -> Data {
        exportObject(storedJSON: storedJSON, secret: secret, extraSecrets: extraSecrets, edits: edits).serialized()
    }

    public static func exportObject(
        storedJSON: JSONValue, secrets: ConfigSecrets, edits: ConfigEdits = ConfigEdits()
    ) -> JSONValue {
        exportObject(storedJSON: storedJSON, secret: secrets.primary, extraSecrets: secrets.others, edits: edits)
    }

    /// Several already exported objects as one array file.
    public static func export(objects: [JSONValue]) -> Data {
        JSONValue.array(objects).serialized()
    }

    /// `secret` replaces the plain placeholder (pass a new key to rotate it); `extraSecrets`
    /// go back to their numbered placeholders.
    public static func exportObject(
        storedJSON: JSONValue, secret: String?, extraSecrets: [JSONValue] = [], edits: ConfigEdits = ConfigEdits()
    ) -> JSONValue {
        var json = storedJSON
        if let name = edits.name {
            json.set(.string(name), at: ["_TTSName"])
        }
        if let max = edits.maxWordCount {
            // Keep the type the file used; exported files write this number as a string.
            let wasNumber = switch json["maxWordCount"] {
            case .int, .double: true
            default: false
            }
            json.set(wasNumber ? .int(Int64(max)) : .string(String(max)), at: ["maxWordCount"])
        }
        if edits.voice != nil || edits.style != nil || edits.speakingLanguage != nil {
            applyTemplateEdits(edits, to: &json)
        }
        if let format = edits.outputFormat { setOutputFormat(format, in: &json) }
        let primary = secret?.trimmed.nonEmpty
        if primary != nil || !extraSecrets.isEmpty {
            json = SecretRedaction.reinserting(primary: primary, others: extraSecrets, into: json)
        }
        return json
    }

    private static func applyTemplateEdits(_ edits: ConfigEdits, to json: inout JSONValue) {
        guard let root = json.objectValue, let step = json[path: ["ttsHandles", 0]]?.objectValue,
              let body = try? TTSConfigImporter.bodyTemplate(step: step, root: root) else {
            return
        }
        var template = body.template
        if let voice = edits.voice { template = SSMLTemplate.settingVoice(voice, in: template) }
        switch edits.style {
        case let .set(style): template = SSMLTemplate.settingStyle(style, in: template)
        case .remove: template = SSMLTemplate.settingStyle(nil, in: template)
        case nil: break
        }
        switch edits.speakingLanguage {
        case let .set(language): template = SSMLTemplate.settingSpeakingLanguage(language, in: template)
        case .remove: template = SSMLTemplate.settingSpeakingLanguage(nil, in: template)
        case nil: break
        }
        json.set(.string(template), at: ["ttsHandles", 0] + body.path)
    }

    /// Updates the header where it already is (step first, then config level), keeping the
    /// name's spelling; otherwise adds it to the step.
    private static func setOutputFormat(_ format: String, in json: inout JSONValue) {
        let headerName = "X-Microsoft-OutputFormat"
        let stepPath: [JSONPathKey] = ["ttsHandles", 0, "httpConfigs", "headers"]
        let topPath: [JSONPathKey] = ["httpConfigs", "headers"]
        for path in [stepPath, topPath] {
            let existing = json[path: path]?.objectValue?.keys.first {
                SecretRedaction.normalizedName($0) == headerName.lowercased()
            }
            if let existing {
                json.set(.string(format), at: path + [.key(existing)])
                return
            }
        }
        guard json[path: ["ttsHandles", 0]]?.objectValue != nil else { return }
        json.set(.string(format), at: stepPath + [.key(headerName)])
    }
}

extension AzureVoiceConfig {
    /// A config created in HereBook, written in the JSON format `TTSConfigImporter` reads, so
    /// the app that defined the format can read it too. With a nil `secret` the key header
    /// holds `SecretRedaction.placeholder` and the result can be stored as is.
    public func makeIReadNoteJSON(
        name: String, secret: String?, id: String = UUID().uuidString, group: String = "Azure"
    ) -> JSONValue {
        // The other app inserts the text into the template as is, so it needs a rule that
        // removes the characters that would break the XML. HereBook itself escapes instead.
        let sanitizer = "@dyn:\nrule=def:[&<>] @=>;\nclean=keyword.jxd_executeRegexRules:rule;"
        let (open, close) = SSMLBuilder.wrappers(for: self)
        let template = SSMLBuilder.document(
            config: self, voice: voice, content: open + SSMLTemplate.contentPlaceholder + close)
        var root: [String: JSONValue] = [
            "_ClassName": .string(TTSConfigImporter.className),
            "_TTSName": .string(name),
            "_TTSConfigID": .string(id),
            "ttsConfigGroup": .string(group),
            "maxWordCount": .string(String(maxRequestCharacters)),
            "ratePercent": .double(legacyRatePercent ?? 0.5),
            "loginUrl": "",
            "httpConfigs": ["useCookies": 1, "headers": [:]],
            "ttsHandles": [
                [
                    "url": .string("https://\(host)\(AzureRequestBuilder.synthesisPath)"),
                    "method": 0,
                    "requestByWebView": 0,
                    "processType": 1,
                    "maxPageCount": 1,
                    "parser": ["playData": "ResponseData"],
                    "params": ["text": [.string(sanitizer), .string(template)]],
                    "httpConfigs": [
                        "useCookies": 1,
                        "customFormatParams": "params[text]",
                        "headers": [
                            "Content-Type": "application/ssml+xml",
                            "X-Microsoft-OutputFormat": .string(outputFormat),
                            "User-Agent": .string(userAgent ?? AzureRequestBuilder.defaultUserAgent),
                            "Ocp-Apim-Subscription-Key": .string(secret?.trimmed.nonEmpty ?? SecretRedaction.placeholder),
                        ],
                    ],
                ],
            ],
        ]
        if !voiceChoices.isEmpty {
            root["voiceList"] = .array(voiceChoices.map { ["name": .string($0.name), "display": .string($0.display)] })
        }
        return .object(root)
    }
}
