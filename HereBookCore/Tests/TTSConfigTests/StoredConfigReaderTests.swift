import CoreModel
import Foundation
import Testing
@testable import TTSConfig

/// The stored-row reader (decision 87): what it accepts from a `ttsConfig` row and what it
/// refuses. The rows are in the other app's format, so the sample is one of its files as an
/// earlier build stored it.
@Suite struct StoredConfigReaderTests {
    @Test func readsTheSample() throws {
        let azure = try #require(try readStored(Fixture.sample()).azure)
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

    /// What an earlier build's import left in a row (`{{HEREBOOK_SECRET}}` for the key, a
    /// marker where the scan removed something) is ignored: the row reads as it did.
    @Test func placeholdersInARowAreIgnored() throws {
        let original = try #require(try readStored(Fixture.sample()).azure)
        let stored = try Fixture.sample(
            (Path.keyHeader, "{{HEREBOOK_SECRET}}"), (["retryCount"], "{{HEREBOOK_REMOVED}}"),
            (Path.stepHeaders + ["X-Api-Key"], "{{HEREBOOK_SECRET:1}}"))
        #expect(try readStored(stored).azure == original)
        let keyless = try Fixture.sample((Path.keyHeader, nil))
        #expect(try readStored(keyless).azure == original)
    }

    // MARK: Key generations and loose types

    @Test func olderForGetMethodKey() throws {
        let post = try Fixture.sample((Path.step + ["method"], nil), (Path.step + ["forGetMethod"], 0))
        #expect(try readStored(post).azure != nil)
        let get = try Fixture.sample((Path.step + ["method"], nil), (Path.step + ["forGetMethod"], 1))
        #expect(try readStored(get).unsupportedReason == .notPOST)
        let getAsString = try Fixture.sample((Path.step + ["method"], nil), (Path.step + ["forGetMethod"], "1"))
        #expect(try readStored(getAsString).unsupportedReason == .notPOST)
        // Neither key: a body template can only be POSTed.
        let neither = try Fixture.sample((Path.step + ["method"], nil))
        #expect(try readStored(neither).azure != nil)
        // The newer key wins when both are present.
        let both = try Fixture.sample((Path.step + ["method"], 0), (Path.step + ["forGetMethod"], 1))
        #expect(try readStored(both).azure != nil)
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
        let azure = try #require(try readStored(json).azure)
        #expect(azure.maxRequestCharacters == 450)
        #expect(azure.legacyRatePercent == 0.5)

        #expect(try readStored(Fixture.sample((Path.step + ["method"], "1"))).unsupportedReason == .notPOST)
        #expect(try readStored(Fixture.sample((Path.step + ["method"], "GET"))).unsupportedReason == .notPOST)
        #expect(try readStored(Fixture.sample((Path.step + ["requestByWebView"], "1"))).unsupportedReason == .webView)
    }

    @Test(arguments: [
        (JSONValue.string(""), RequestSize.defaultCharacters), (.null, RequestSize.defaultCharacters), (.string("abc"), RequestSize.defaultCharacters), (.int(0), RequestSize.defaultCharacters),
        (.string("-5"), RequestSize.defaultCharacters),
        (.string("700"), 700), (.int(700), 700), (.double(699.9), 699), (.string(" 250 "), 250),
        (.string("10"), 50), (.int(49), 50), (.string("1000"), 1000), (.string("5000"), 2000),
        (.double(1e30), 2000),
    ])
    func maxWordCountBecomesTheRequestSize(value: JSONValue, expected: Int) throws {
        let azure = try #require(try readStored(Fixture.sample((["maxWordCount"], value))).azure)
        #expect(azure.maxRequestCharacters == expected)
    }

    @Test func missingMaxWordCountAndRatePercent() throws {
        let azure = try #require(try readStored(Fixture.sample((["maxWordCount"], nil), (["ratePercent"], nil))).azure)
        #expect(azure.maxRequestCharacters == RequestSize.defaultCharacters)
        #expect(azure.legacyRatePercent == nil)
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
        let azure = try #require(try readStored(json).azure)
        #expect(azure.outputFormat == "audio-48khz-96kbitrate-mono-mp3")
        #expect(azure.userAgent == "TopAgent")
    }

    @Test func headerNamesWithSurroundingWhiteSpace() throws {
        let json = try Fixture.sample(
            (Path.stepHeaders, ["Ocp-Apim-Subscription-Key ": .string(Fixture.fakeKey), "X-Microsoft-OutputFormat\t": "riff-24khz-16bit-mono-pcm"]))
        #expect(try readStored(json).azure?.outputFormat == "riff-24khz-16bit-mono-pcm")
    }

    @Test func missingKeyAndFormatStillRead() throws {
        let json = try Fixture.sample((Path.stepHeaders, ["Content-Type": "application/ssml+xml"]))
        let azure = try #require(try readStored(json).azure)
        #expect(azure.outputFormat == AzureVoiceConfig.defaultOutputFormat)
        #expect(azure.userAgent == nil)
    }

    // MARK: Templates

    @Test func styledTemplate() throws {
        let template = speak(
            "<voice name='zh-CN-XiaoxiaoNeural'>"
                + "<mstts:express-as style=\"cheerful\" styledegree=\"1.5\" role=\"Girl\">"
                + "<prosody pitch=\"+5%\" rate=\"-10%\">%@content&</prosody>"
                + "</mstts:express-as></voice>",
            attributes: "xml:lang='zh-CN'")
        let azure = try #require(try readStored(Fixture.sample(template: template)).azure)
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
        let azure = try #require(try readStored(Fixture.sample(template: template)).azure)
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
        guard case .unsupportedSSML = try readStored(Fixture.sample(template: template)).unsupportedReason else {
            Issue.record("accepted: \(inner)")
            return
        }
    }

    @Test func prosodyOutsideExpressAsAndBareTextPlaceholder() throws {
        let template = speak(
            "\n  <voice name=\"zh-CN-YunxiNeural\">\n    <prosody pitch=\"high\">"
                + "<mstts:express-as style=\"sad\">%@</mstts:express-as></prosody>\n  </voice>\n")
        let azure = try #require(try readStored(Fixture.sample(template: template)).azure)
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
        let azure = try #require(try readStored(Fixture.sample(template: template)).azure)
        #expect(azure.serverRate == nil)
        #expect(azure.pitch == nil)
        #expect(SSMLBuilder().ssml(for: "你好", config: azure).contains("prosody") == false)
    }

    @Test func prosodyValuesThatDoChangeSomethingAreKept() throws {
        let template = speak(
            "<voice name=\"zh-CN-XiaoxiaoNeural\"><prosody rate=\"1.2\" pitch=\"+10Hz\">%@content&</prosody></voice>")
        let azure = try #require(try readStored(Fixture.sample(template: template)).azure)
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
        let azure = try #require(try readStored(json).azure)
        #expect(azure.voice == "zh-CN-YunxiNeural")
        #expect(azure.voiceChoices == [
            .init(name: "zh-CN-YunxiNeural", display: "云希"),
            .init(name: "zh-CN-XiaoyiNeural", display: "晓伊"),
            .init(name: "en-US-AvaNeural", display: "en-US-AvaNeural"),
        ])
    }

    @Test func voiceListIsKeptWithALiteralVoice() throws {
        let json = try Fixture.sample((["voiceList"], [["name": "zh-CN-YunxiNeural", "display": "云希"]]))
        let azure = try #require(try readStored(json).azure)
        #expect(azure.voice == "zh-CN-XiaoxiaoMultilingualNeural")
        #expect(azure.voiceChoices == [.init(name: "zh-CN-YunxiNeural", display: "云希")])
    }

    @Test func templateWithoutLanguage() throws {
        let template = "<speak version=\"1.0\"><voice name=\"ja-JP-NanamiNeural\">%@content&</voice></speak>"
        let azure = try #require(try readStored(Fixture.sample(template: template)).azure)
        #expect(azure.language == nil)
        #expect(azure.effectiveLanguage == "ja-JP")
    }

    @Test func bodyParamShapes() throws {
        let template = try #require(try Fixture.sample()[path: Path.template])
        // A plain string instead of [script, template].
        #expect(try readStored(Fixture.sample((Path.step + ["params", "text"], template))).azure != nil)
        // A one-element array.
        #expect(try readStored(Fixture.sample((Path.step + ["params", "text"], [template]))).azure != nil)
        // Another param name, named by customFormatParams, next to an unrelated param.
        let renamed = try Fixture.sample(
            (Path.step + ["params"], ["ssml": template, "lang": "zh"]),
            (Path.step + ["httpConfigs", "customFormatParams"], "params[ssml]"))
        #expect(try readStored(renamed).azure != nil)
        // customFormatParams at config level only.
        let topLevel = try Fixture.sample(
            (Path.step + ["params"], ["ssml": template, "lang": "zh"]),
            (Path.step + ["httpConfigs", "customFormatParams"], nil),
            (["httpConfigs", "customFormatParams"], "params[ssml]"))
        #expect(try readStored(topLevel).azure != nil)
        // No customFormatParams and a single param: that param is the body.
        let single = try Fixture.sample((Path.step + ["httpConfigs", "customFormatParams"], nil))
        #expect(try readStored(single).azure != nil)
    }

    // MARK: Hosts

    @Test func azureChinaHost() throws {
        let json = try Fixture.sample((Path.url, "https://chinaeast2.tts.speech.azure.cn/cognitiveservices/v1"))
        let azure = try #require(try readStored(json).azure)
        #expect(azure.region == "chinaeast2")
        #expect(azure.host == "chinaeast2.tts.speech.azure.cn")
    }

    @Test func hostCaseTrailingSlashAndDefaultPort() throws {
        let json = try Fixture.sample((Path.url, " HTTPS://WestEurope.TTS.Speech.Microsoft.com:443/cognitiveservices/v1/ "))
        let azure = try #require(try readStored(json).azure)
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
        let azure = try #require(try readStored(Fixture.sample((Path.script, .string(script)))).azure)
        #expect(azure.serverRate == "+10%")
        #expect(azure.voice == "zh-CN-XiaoxiaoMultilingualNeural")
    }
}
