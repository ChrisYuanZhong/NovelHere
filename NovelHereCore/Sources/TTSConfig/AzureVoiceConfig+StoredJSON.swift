import Foundation

extension AzureVoiceConfig {
    /// The row of a voice made in NovelHere, in the format `StoredConfigReader` reads (the
    /// format of the user-exported config files): what Add Voice stores and the voice
    /// editor writes again on every save. It holds no key, and no key header: requests take
    /// the key from the Keychain (`AzureRequestBuilder`).
    ///
    /// `maxWordCount` is the later request size the voice falls back to without the user's
    /// own (`requestSize` empty): a voice an earlier build imported keeps its file's size
    /// (700) through an editor save.
    public func makeStoredJSON(name: String, id: String, group: String = "Azure") -> JSONValue {
        // Apps that read this format insert the text into the template as is, so it needs a
        // rule that removes the characters that would break the XML. NovelHere itself escapes
        // instead.
        let sanitizer = "@dyn:\nrule=def:[&<>] @=>;\nclean=keyword.jxd_executeRegexRules:rule;"
        let (open, close) = SSMLBuilder.wrappers(for: self)
        let template = SSMLBuilder.document(
            config: self, voice: voice, content: open + SSMLTemplate.contentPlaceholder + close)
        var root: [String: JSONValue] = [
            "_ClassName": .string(StoredConfigReader.className),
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
