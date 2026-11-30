import CoreModel
import Foundation
import Testing
@testable import TTSConfig

@Suite struct ImporterTests {
    @Test func importsTheSample() throws {
        let configs = try TTSConfigImporter.importConfigs(from: Fixture.sampleData())
        try #require(configs.count == 1)
        let imported = configs[0]
        #expect(imported.id == "01K7ZZ4S2NJ15D0BCJK1X6EH7N")
        #expect(imported.name == "☁️ Azure 晓晓 多语言 Gina")
        #expect(imported.group == "☁️ Azure")
        #expect(imported.secret == Fixture.fakeKey)
        #expect(imported.destinationHost == "westus.tts.speech.microsoft.com")

        let azure = try #require(imported.azure)
        #expect(azure.voice == "zh-CN-XiaoxiaoMultilingualNeural")
        #expect(azure.region == "westus")
        #expect(azure.host == "westus.tts.speech.microsoft.com")
        #expect(azure.language == "zh-CN")
        #expect(azure.outputFormat == "audio-24khz-48kbitrate-mono-mp3")
        #expect(azure.userAgent == "AiyueTTS")
        #expect(azure.maxRequestCharacters == 700)
        #expect(azure.legacyRatePercent == 0.6600000262260437)
        #expect(azure.style == nil && azure.styleDegree == nil && azure.role == nil)
        #expect(azure.pitch == nil && azure.serverRate == nil)
        #expect(azure.voiceChoices.isEmpty)
        #expect(azure.limits == .init(requestsPerMinute: 20, monthlyAllowance: 500_000))
    }

    @Test func sampleSecretIsNotInStoredJSON() throws {
        let imported = try #require(TTSConfigImporter.importConfigs(from: Fixture.sampleData()).first)
        let stored = String(decoding: imported.storedJSON.serialized(), as: UTF8.self)
        #expect(!stored.contains(Fixture.fakeKey))
        #expect(stored.contains(SecretRedaction.placeholder))
        #expect(imported.storedJSON[path: Path.keyHeader] == .string(SecretRedaction.placeholder))
        // Everything that is not a secret is still there, unknown keys included.
        #expect(imported.storedJSON["retryCount"] == "")
        #expect(imported.storedJSON[path: Path.step + ["nextPageForGetMedthod"]] == 1)
        #expect(imported.storedJSON[path: Path.template] == (try Fixture.sample())[path: Path.template])
    }

    @Test func acceptsAnArrayAndKeepsOrder() throws {
        let second = try Fixture.sample(
            (["_TTSName"], "Second"), (["_TTSConfigID"], "id-2"),
            (Path.url, "https://tts.example.com/v1/speech"), (Path.keyHeader, "other-key"))
        let data = JSONValue.array([try Fixture.sample(), .int(7), second]).serialized()
        let configs = try TTSConfigImporter.importConfigs(from: data)
        #expect(configs.map(\.id) == ["01K7ZZ4S2NJ15D0BCJK1X6EH7N", "id-2"])
        #expect(configs[0].azure != nil)
        #expect(configs[1].unsupportedReason == .notAzureHost)
        #expect(configs[1].name == "Second")
        #expect(configs[1].secret == "other-key")
        #expect(configs[1].destinationHost == "tts.example.com")
    }

    @Test func rejectsInputThatIsNotAConfigFile() {
        #expect(throws: TTSConfigImportError.invalidJSON) {
            try TTSConfigImporter.importConfigs(from: Data("{not json".utf8))
        }
        #expect(throws: TTSConfigImportError.invalidJSON) {
            try TTSConfigImporter.importConfigs(from: Data())
        }
        #expect(throws: TTSConfigImportError.notObjectOrArray) {
            try TTSConfigImporter.importConfigs(from: Data("\"text\"".utf8))
        }
        #expect(throws: TTSConfigImportError.noConfigs) {
            try TTSConfigImporter.importConfigs(from: Data("[]".utf8))
        }
        #expect(throws: TTSConfigImportError.noConfigs) {
            try TTSConfigImporter.importConfigs(from: Data("[1, \"a\"]".utf8))
        }
    }

    @Test func toleratesByteOrderMarkAndTrailingCommas() throws {
        var withBOM = Data([0xEF, 0xBB, 0xBF])
        withBOM.append(try Fixture.sampleData())
        #expect(try TTSConfigImporter.importConfigs(from: withBOM).first?.azure != nil)

        let text = String(decoding: try Fixture.sampleData(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trailingComma = "[" + text + ",]"
        #expect(try TTSConfigImporter.importConfigs(from: Data(trailingComma.utf8)).count == 1)

        let utf16 = try #require(text.data(using: .utf16))
        #expect(try TTSConfigImporter.importConfigs(from: utf16).first?.secret == Fixture.fakeKey)
    }

    // MARK: Key generations and loose types

    @Test func olderForGetMethodKey() throws {
        let post = try Fixture.sample((Path.step + ["method"], nil), (Path.step + ["forGetMethod"], 0))
        #expect(try importOne(post).azure != nil)
        let get = try Fixture.sample((Path.step + ["method"], nil), (Path.step + ["forGetMethod"], 1))
        #expect(try importOne(get).unsupportedReason == .notPOST)
        let getAsString = try Fixture.sample((Path.step + ["method"], nil), (Path.step + ["forGetMethod"], "1"))
        #expect(try importOne(getAsString).unsupportedReason == .notPOST)
        // Neither key: a body template can only be POSTed.
        let neither = try Fixture.sample((Path.step + ["method"], nil))
        #expect(try importOne(neither).azure != nil)
        // The newer key wins when both are present.
        let both = try Fixture.sample((Path.step + ["method"], 0), (Path.step + ["forGetMethod"], 1))
        #expect(try importOne(both).azure != nil)
    }

    @Test func numbersAsStringsAndStringsAsNumbers() throws {
        let json = try Fixture.sample(
            (Path.step + ["method"], "0"),
            (Path.step + ["requestByWebView"], "0"),
            (Path.step + ["processType"], "1"),
            (["maxWordCount"], 450),
            (["ratePercent"], "0.5"),
            (["_TTSConfigID"], 123456789),
            (["loginUrl"], nil))
        let imported = try importOne(json)
        let azure = try #require(imported.azure)
        #expect(imported.id == "123456789")
        #expect(azure.maxRequestCharacters == 450)
        #expect(azure.legacyRatePercent == 0.5)

        #expect(try importOne(Fixture.sample((Path.step + ["method"], "1"))).unsupportedReason == .notPOST)
        #expect(try importOne(Fixture.sample((Path.step + ["method"], "GET"))).unsupportedReason == .notPOST)
        #expect(try importOne(Fixture.sample((Path.step + ["requestByWebView"], "1"))).unsupportedReason == .webView)
    }

    @Test(arguments: [
        (JSONValue.string(""), RequestSize.defaultCharacters), (.null, RequestSize.defaultCharacters), (.string("abc"), RequestSize.defaultCharacters), (.int(0), RequestSize.defaultCharacters),
        (.string("-5"), RequestSize.defaultCharacters),
        (.string("700"), 700), (.int(700), 700), (.double(699.9), 699), (.string(" 250 "), 250),
        (.string("10"), 50), (.int(49), 50), (.string("1000"), 1000), (.string("5000"), 1000),
        (.double(1e30), 1000),
    ])
    func maxWordCountBecomesTheRequestSize(value: JSONValue, expected: Int) throws {
        let azure = try #require(try importOne(Fixture.sample((["maxWordCount"], value))).azure)
        #expect(azure.maxRequestCharacters == expected)
    }

    @Test func missingMaxWordCountAndRatePercent() throws {
        let azure = try #require(try importOne(Fixture.sample((["maxWordCount"], nil), (["ratePercent"], nil))).azure)
        #expect(azure.maxRequestCharacters == RequestSize.defaultCharacters)
        #expect(azure.legacyRatePercent == nil)
    }

    @Test func missingIdGetsAStableOne() throws {
        let json = try Fixture.sample((["_TTSConfigID"], nil))
        let first = try importOne(json)
        let second = try importOne(json)
        #expect(first.id.hasPrefix("hb-") && first.id.count == 27)
        #expect(first.id == second.id)
        let other = try importOne(Fixture.sample((["_TTSConfigID"], ""), (["_TTSName"], "Other")))
        #expect(other.id.hasPrefix("hb-") && other.id != first.id)
    }

    // MARK: Headers

    @Test func headersAreCaseInsensitiveAndTheStepWins() throws {
        let json = try Fixture.sample(
            (Path.stepHeaders, [
                "OCP-APIM-SUBSCRIPTION-KEY": "step-key",
                "x-microsoft-outputformat": "audio-48khz-96kbitrate-mono-mp3",
            ]),
            (["httpConfigs", "headers"], [
                "Ocp-Apim-Subscription-Key": "top-key",
                "X-MICROSOFT-OUTPUTFORMAT": "riff-24khz-16bit-mono-pcm",
                "USER-AGENT": "TopAgent",
            ]))
        let imported = try importOne(json)
        let azure = try #require(imported.azure)
        #expect(imported.secret == "step-key")
        #expect(azure.outputFormat == "audio-48khz-96kbitrate-mono-mp3")
        #expect(azure.userAgent == "TopAgent")
        let stored = String(decoding: imported.storedJSON.serialized(), as: UTF8.self)
        #expect(!stored.contains("step-key") && !stored.contains("top-key"))
    }

    @Test func keyOnlyAtConfigLevel() throws {
        let json = try Fixture.sample(
            (Path.keyHeader, nil), (["httpConfigs", "headers"], ["Ocp-Apim-Subscription-Key": " top-key\n"]))
        let imported = try importOne(json)
        #expect(imported.azure != nil)
        #expect(imported.secret == "top-key")
    }

    @Test func missingKeyAndFormatStillImport() throws {
        let json = try Fixture.sample((Path.stepHeaders, ["Content-Type": "application/ssml+xml"]))
        let imported = try importOne(json)
        let azure = try #require(imported.azure)
        #expect(imported.secret == nil)
        #expect(azure.outputFormat == AzureVoiceConfig.defaultOutputFormat)
        #expect(azure.userAgent == nil)
    }

    @Test func otherSecretHeadersAreRedactedToo() throws {
        let json = try Fixture.sample(
            (Path.url, "https://api.example.com/tts"),
            (Path.stepHeaders, [
                "Authorization": "Bearer abc.def", "X-Api-Key": "k-123", "api-key": "k-456",
                "Token": "t-789", "X-Auth-Token": "t-000", "Cookie": "sid=1", "Accept": "audio/mpeg",
                "X-Empty-Token": "",
            ]))
        let imported = try importOne(json)
        let stored = String(decoding: imported.storedJSON.serialized(), as: UTF8.self)
        for secret in ["Bearer abc.def", "k-123", "k-456", "t-789", "t-000", "sid=1"] {
            #expect(!stored.contains(secret))
        }
        #expect(imported.storedJSON[path: Path.stepHeaders + ["Accept"]] == "audio/mpeg")
        #expect(imported.storedJSON[path: Path.stepHeaders + ["X-Empty-Token"]] == "")
        // No Azure key: the first secret header in sorted order stands in.
        #expect(imported.secret == "Bearer abc.def")
    }

    @Test(arguments: [
        "ocp-apim-subscription-key", "Authorization", "Proxy-Authorization", "api-key", "X-API-KEY", "apikey",
        "token", "X-Access-Token", "X-Secret", "key", "app_key", "Cookie",
    ])
    func secretHeaderNames(name: String) {
        #expect(SecretRedaction.isSecretHeaderName(name))
    }

    @Test(arguments: ["Content-Type", "User-Agent", "X-Microsoft-OutputFormat", "Accept", "Keep-Alive", "Monkey"])
    func ordinaryHeaderNames(name: String) {
        #expect(!SecretRedaction.isSecretHeaderName(name))
    }

    @Test func reimportingARedactedConfigHasNoSecret() throws {
        let stored = try #require(TTSConfigImporter.importConfigs(from: Fixture.sampleData()).first).storedJSON
        let again = try importOne(stored)
        #expect(again.secret == nil)
        #expect(again.azure != nil)
        #expect(again.storedJSON == stored)
        #expect(TTSConfigImporter.classify(stored) == again.kind)
    }

    // MARK: Templates

    @Test func styledTemplate() throws {
        let template = speak(
            "<voice name='zh-CN-XiaoxiaoNeural'>"
                + "<mstts:express-as style=\"cheerful\" styledegree=\"1.5\" role=\"Girl\">"
                + "<prosody pitch=\"+5%\" rate=\"-10%\">%@content&</prosody>"
                + "</mstts:express-as></voice>",
            attributes: "xml:lang='zh-CN'")
        let azure = try #require(try importOne(Fixture.sample(template: template)).azure)
        #expect(azure.voice == "zh-CN-XiaoxiaoNeural")
        #expect(azure.style == "cheerful")
        #expect(azure.styleDegree == "1.5")
        #expect(azure.role == "Girl")
        #expect(azure.pitch == "+5%")
        #expect(azure.serverRate == "-10%")
    }

    /// design-2 §7.6: a multilingual voice's speaking language, `<lang xml:lang>`.
    @Test func theSpeakingLanguageIsRead() throws {
        let template = speak(
            "<voice name=\"zh-CN-XiaoxiaoMultilingualNeural\"><mstts:express-as style=\"story\">"
                + "<lang xml:lang=\"en-US\"><prosody rate=\"1.35\">%@content&</prosody></lang>"
                + "</mstts:express-as></voice>")
        let azure = try #require(try importOne(Fixture.sample(template: template)).azure)
        #expect(azure.speakingLanguage == "en-US")
        #expect(azure.style == "story")
        #expect(azure.serverRate == "1.35")
        #expect(azure.fingerprint.style == "story|lang=en-US")
        #expect(SSMLBuilder().ssml(for: "Hi", config: azure).contains(
            "<mstts:express-as style=\"story\"><lang xml:lang=\"en-US\"><prosody rate=\"1.35\">Hi</prosody></lang>"))
    }

    @Test(arguments: [
        "<lang>%@content&</lang>", "<lang xml:lang=\" \">%@content&</lang>",
        "<lang xml:lang=\"en-US\" extra=\"1\">%@content&</lang>",
        "<lang xml:lang=\"en-US\"><lang xml:lang=\"fr-FR\">%@content&</lang></lang>",
    ])
    func aLangElementHereBookCannotSendIsRefused(inner: String) throws {
        let template = speak("<voice name=\"zh-CN-XiaoxiaoMultilingualNeural\">\(inner)</voice>")
        guard case .unsupportedSSML = try importOne(Fixture.sample(template: template)).unsupportedReason else {
            Issue.record("accepted: \(inner)")
            return
        }
    }

    @Test func prosodyOutsideExpressAsAndBareTextPlaceholder() throws {
        let template = speak(
            "\n  <voice name=\"zh-CN-YunxiNeural\">\n    <prosody pitch=\"high\">"
                + "<mstts:express-as style=\"sad\">%@</mstts:express-as></prosody>\n  </voice>\n")
        let azure = try #require(try importOne(Fixture.sample(template: template)).azure)
        #expect(azure.voice == "zh-CN-YunxiNeural")
        #expect(azure.style == "sad")
        #expect(azure.pitch == "high")
        #expect(azure.serverRate == nil)
    }

    @Test(arguments: [
        ("0%", "0%"), ("+0%", "+0Hz"), ("default", "medium"), ("1", "-0st"), ("1.0", "+0.0%"), ("", ""),
    ])
    func prosodyThatChangesNothingIsDropped(rate: String, pitch: String) throws {
        let template = speak(
            "<voice name=\"zh-CN-XiaoxiaoNeural\"><prosody rate=\"\(rate)\" pitch=\"\(pitch)\">%@content&</prosody></voice>")
        let azure = try #require(try importOne(Fixture.sample(template: template)).azure)
        #expect(azure.serverRate == nil)
        #expect(azure.pitch == nil)
        #expect(SSMLBuilder().ssml(for: "你好", config: azure).contains("prosody") == false)
    }

    @Test func prosodyValuesThatDoChangeSomethingAreKept() throws {
        let template = speak(
            "<voice name=\"zh-CN-XiaoxiaoNeural\"><prosody rate=\"1.2\" pitch=\"+10Hz\">%@content&</prosody></voice>")
        let azure = try #require(try importOne(Fixture.sample(template: template)).azure)
        #expect(azure.serverRate == "1.2")
        #expect(azure.pitch == "+10Hz")
    }

    @Test func voiceListWithVoiceNamePlaceholder() throws {
        let json = try Fixture.sample(
            (Path.template, .string(speak("<voice name=\"%@voiceName&\">%@content&</voice>"))),
            (["voiceList"], [
                ["name": "zh-CN-YunxiNeural", "display": "云希"],
                ["name": "zh-CN-XiaoyiNeural", "display": "晓伊"],
                ["display": "no name"],
                ["name": "en-US-AvaNeural"],
            ]))
        let azure = try #require(try importOne(json).azure)
        #expect(azure.voice == "zh-CN-YunxiNeural")
        #expect(azure.voiceChoices == [
            .init(name: "zh-CN-YunxiNeural", display: "云希"),
            .init(name: "zh-CN-XiaoyiNeural", display: "晓伊"),
            .init(name: "en-US-AvaNeural", display: "en-US-AvaNeural"),
        ])
    }

    @Test func voiceListIsKeptWithALiteralVoice() throws {
        let json = try Fixture.sample((["voiceList"], [["name": "zh-CN-YunxiNeural", "display": "云希"]]))
        let azure = try #require(try importOne(json).azure)
        #expect(azure.voice == "zh-CN-XiaoxiaoMultilingualNeural")
        #expect(azure.voiceChoices == [.init(name: "zh-CN-YunxiNeural", display: "云希")])
    }

    @Test func templateWithoutLanguage() throws {
        let template = "<speak version=\"1.0\"><voice name=\"ja-JP-NanamiNeural\">%@content&</voice></speak>"
        let azure = try #require(try importOne(Fixture.sample(template: template)).azure)
        #expect(azure.language == nil)
        #expect(azure.effectiveLanguage == "ja-JP")
    }

    @Test func bodyParamShapes() throws {
        let template = try #require(try Fixture.sample()[path: Path.template])
        // A plain string instead of [script, template].
        #expect(try importOne(Fixture.sample((Path.step + ["params", "text"], template))).azure != nil)
        // A one-element array.
        #expect(try importOne(Fixture.sample((Path.step + ["params", "text"], [template]))).azure != nil)
        // Another param name, named by customFormatParams, next to an unrelated param.
        let renamed = try Fixture.sample(
            (Path.step + ["params"], ["ssml": template, "lang": "zh"]),
            (Path.step + ["httpConfigs", "customFormatParams"], "params[ssml]"))
        #expect(try importOne(renamed).azure != nil)
        // customFormatParams at config level only.
        let topLevel = try Fixture.sample(
            (Path.step + ["params"], ["ssml": template, "lang": "zh"]),
            (Path.step + ["httpConfigs", "customFormatParams"], nil),
            (["httpConfigs", "customFormatParams"], "params[ssml]"))
        #expect(try importOne(topLevel).azure != nil)
        // No customFormatParams and a single param: that param is the body.
        let single = try Fixture.sample((Path.step + ["httpConfigs", "customFormatParams"], nil))
        #expect(try importOne(single).azure != nil)
    }

    // MARK: Hosts

    @Test func azureChinaHost() throws {
        let json = try Fixture.sample((Path.url, "https://chinaeast2.tts.speech.azure.cn/cognitiveservices/v1"))
        let azure = try #require(try importOne(json).azure)
        #expect(azure.region == "chinaeast2")
        #expect(azure.host == "chinaeast2.tts.speech.azure.cn")
    }

    @Test func hostCaseTrailingSlashAndDefaultPort() throws {
        let json = try Fixture.sample((Path.url, " HTTPS://WestEurope.TTS.Speech.Microsoft.com:443/cognitiveservices/v1/ "))
        let azure = try #require(try importOne(json).azure)
        #expect(azure.region == "westeurope")
        #expect(azure.host == "westeurope.tts.speech.microsoft.com")
    }

    // MARK: Dyn script

    @Test func recognizesTheSanitizerIdiom() throws {
        let sampleScript = try #require(try Fixture.sample()[path: Path.script]?.stringValue)
        #expect(DynScript.recognize(sampleScript) == .init(wrapperFormat: nil))
        #expect(DynScript.recognize("@dyn:\nrule=def:[&<>] @=>;\nclean=keyword.jxd_executeRegexRules:rule;") != nil)
        #expect(DynScript.recognize("  @dyn: a = def:&amp; @=>and; b = keyword.jxd_executeRegexRules: a") != nil)
        // A rule that itself contains ";".
        #expect(DynScript.recognize("@dyn:\np=def:& @=>&amp;;\ntxt=keyword.jxd_executeRegexRules:p;") != nil)
    }

    @Test func recognizesTheOptionalFormatCall() {
        let script = "@dyn:\np=def:&|\\< @=>;\ntxt=keyword.jxd_executeRegexRules:p;\nout=format('<prosody rate=\"+10%\">%@</prosody>', txt);"
        #expect(DynScript.recognize(script) == .init(wrapperFormat: "<prosody rate=\"+10%\">%@</prosody>"))
        let bare = "@dyn:\np=def:&|\\< @=>;\ntxt=keyword.jxd_executeRegexRules:p;\nformat(\"[%@]\", txt)"
        #expect(DynScript.recognize(bare) == .init(wrapperFormat: "[%@]"))
    }

    @Test(arguments: [
        "@dyn:\nsign=keyword.md5;",
        "@dyn:\np=def:&|\\< @=>;\ntxt=keyword.jxd_executeRegexRules:q;",
        "@dyn:\np=def:&|\\< @=>;\ntxt=keyword.jxd_executeRegexRules:p;\nurl=http.get:txt;",
        "@dyn:\np=def:&|\\< @=>;\ntxt=keyword.jxd_executeRegexRules:p;\nout=format('%@ and %@', txt);",
        "@dyn:\np=def:&|\\< @=>;\ntxt=keyword.jxd_executeRegexRules:p;\nout=format('<b>%@</b>', other);",
        "@dyn:\np=def:&|\\< @=>;\ntxt=other.jxd_executeRegexRules:p;",
        "@js:\nreturn keyword",
        "@dyn:",
        "",
    ])
    func otherScriptsAreNotRecognized(script: String) {
        #expect(DynScript.recognize(script) == nil)
    }

    @Test func formatCallMarkupBecomesPartOfTheTemplate() throws {
        let script = "@dyn:\np=def:&|\\< @=>;\ntxt=keyword.jxd_executeRegexRules:p;\nout=format('<prosody rate=\"+10%\">%@</prosody>', txt);"
        let azure = try #require(try importOne(Fixture.sample((Path.script, .string(script)))).azure)
        #expect(azure.serverRate == "+10%")
        #expect(azure.voice == "zh-CN-XiaoxiaoMultilingualNeural")
    }
}
