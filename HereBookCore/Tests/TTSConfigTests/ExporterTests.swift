import CoreModel
import Foundation
import Testing
@testable import TTSConfig

@Suite struct ExporterTests {
    private func imported(_ json: JSONValue? = nil) throws -> ImportedCloudConfig {
        try importOne(try json ?? Fixture.sample())
    }

    @Test func roundTripIsSemanticallyIdentical() throws {
        let original = try Fixture.sample()
        let config = try imported()
        let exported = TTSConfigExporter.export(storedJSON: config.storedJSON, secret: config.secret)
        #expect(try JSONValue.parse(exported) == original)
        // And against an independent parser.
        let a = try JSONSerialization.jsonObject(with: exported) as? NSDictionary
        let b = try JSONSerialization.jsonObject(with: Fixture.sampleData()) as? NSDictionary
        #expect(a != nil && a == b)
    }

    @Test func unknownFieldsSurviveTheRoundTrip() throws {
        let original = try Fixture.sample(
            (["futureField"], ["a": [1, 2.5, ["b": nil]], "c": true, "big": 9_007_199_254_740_993]),
            (Path.step + ["anotherField"], ["x": "y"]),
            (["voiceList"], [["name": "zh-CN-YunxiNeural", "display": "云希", "extra": 1]]))
        let config = try imported(original)
        let exported = try JSONValue.parse(TTSConfigExporter.export(storedJSON: config.storedJSON, secret: config.secret))
        #expect(exported == original)
        #expect(exported[path: ["futureField", "big"]] == .int(9_007_199_254_740_993))
    }

    @Test func roundTripOfAnUnsupportedConfig() throws {
        let original = try Fixture.sample(
            (Path.url, "https://api.example.com/tts"), (Path.keyHeader, nil),
            (Path.stepHeaders + ["Authorization"], "Bearer abc"))
        let config = try imported(original)
        #expect(config.unsupportedReason == .notAzureHost)
        let exported = try JSONValue.parse(TTSConfigExporter.export(storedJSON: config.storedJSON, secret: config.secret))
        #expect(exported == original)
    }

    @Test func exportWithoutSecretKeepsThePlaceholder() throws {
        let config = try imported()
        let exported = TTSConfigExporter.export(storedJSON: config.storedJSON, secret: nil)
        let text = String(decoding: exported, as: UTF8.self)
        #expect(!text.contains(Fixture.fakeKey))
        #expect(try JSONValue.parse(exported)[path: Path.keyHeader] == .string(SecretRedaction.placeholder))
    }

    @Test func aRotatedKeyIsWrittenOnExport() throws {
        let config = try imported()
        let exported = try JSONValue.parse(TTSConfigExporter.export(storedJSON: config.storedJSON, secret: " new-key "))
        #expect(exported[path: Path.keyHeader] == "new-key")
    }

    @Test func arrayExport() throws {
        let config = try imported()
        let object = TTSConfigExporter.exportObject(storedJSON: config.storedJSON, secret: config.secret)
        let again = try TTSConfigImporter.importConfigs(from: TTSConfigExporter.export(objects: [object, object]))
        #expect(again.count == 2)
        #expect(again.allSatisfy { $0.secret == Fixture.fakeKey && $0.azure == config.azure })
    }

    // MARK: Edits

    @Test func editsChangeOnlyTheirFields() throws {
        let original = try Fixture.sample()
        let config = try imported()
        let edits = ConfigEdits(
            name: "新的名字", voice: "zh-CN-YunxiNeural", style: .set("chat"), maxWordCount: 500,
            outputFormat: "audio-48khz-96kbitrate-mono-mp3")
        let exported = try JSONValue.parse(
            TTSConfigExporter.export(storedJSON: config.storedJSON, secret: config.secret, edits: edits))

        let again = try importOne(exported)
        let azure = try #require(again.azure)
        #expect(again.name == "新的名字")
        #expect(again.secret == Fixture.fakeKey)
        #expect(azure.voice == "zh-CN-YunxiNeural")
        #expect(azure.style == "chat")
        #expect(azure.maxRequestCharacters == 500)
        #expect(azure.outputFormat == "audio-48khz-96kbitrate-mono-mp3")
        #expect(azure.language == "zh-CN")

        // The file wrote maxWordCount as a string, so it stays one.
        #expect(exported["maxWordCount"] == "500")
        #expect(exported[path: Path.template]?.stringValue == speak(
            "<voice name=\"zh-CN-YunxiNeural\"><mstts:express-as style=\"chat\">%@content&</mstts:express-as></voice>"))

        // Putting the four edited values back gives the original file.
        var restored = exported
        for path in [["_TTSName"], ["maxWordCount"], Path.template, Path.stepHeaders + ["X-Microsoft-OutputFormat"]] {
            restored.set(original[path: path], at: path)
        }
        #expect(restored == original)
    }

    @Test func noEditsMeansNoChange() throws {
        let config = try imported()
        #expect(TTSConfigExporter.exportObject(storedJSON: config.storedJSON, secret: nil, edits: ConfigEdits())
            == config.storedJSON)
    }

    @Test func maxWordCountKeepsANumericType() throws {
        let config = try imported(Fixture.sample((["maxWordCount"], 700)))
        let exported = TTSConfigExporter.exportObject(
            storedJSON: config.storedJSON, secret: nil, edits: ConfigEdits(maxWordCount: 300))
        #expect(exported["maxWordCount"] == .int(300))
        guard case .int = exported["maxWordCount"] else {
            Issue.record("maxWordCount should stay a number")
            return
        }
    }

    @Test func outputFormatHeaderKeepsItsSpellingAndPlace() throws {
        let lowercase = try imported(Fixture.sample(
            (Path.stepHeaders + ["X-Microsoft-OutputFormat"], nil),
            (Path.stepHeaders + ["x-microsoft-outputformat"], "audio-16khz-32kbitrate-mono-mp3")))
        let edits = ConfigEdits(outputFormat: "ogg-24khz-16bit-mono-opus")
        var exported = TTSConfigExporter.exportObject(storedJSON: lowercase.storedJSON, secret: nil, edits: edits)
        #expect(exported[path: Path.stepHeaders + ["x-microsoft-outputformat"]] == "ogg-24khz-16bit-mono-opus")
        #expect(exported[path: Path.stepHeaders + ["X-Microsoft-OutputFormat"]] == nil)

        let topLevel = try imported(Fixture.sample(
            (Path.stepHeaders + ["X-Microsoft-OutputFormat"], nil),
            (["httpConfigs", "headers", "X-Microsoft-OutputFormat"], "audio-16khz-32kbitrate-mono-mp3")))
        exported = TTSConfigExporter.exportObject(storedJSON: topLevel.storedJSON, secret: nil, edits: edits)
        #expect(exported[path: ["httpConfigs", "headers", "X-Microsoft-OutputFormat"]] == "ogg-24khz-16bit-mono-opus")
        #expect(exported[path: Path.stepHeaders + ["X-Microsoft-OutputFormat"]] == nil)

        let absent = try imported(Fixture.sample((Path.stepHeaders + ["X-Microsoft-OutputFormat"], nil)))
        exported = TTSConfigExporter.exportObject(storedJSON: absent.storedJSON, secret: nil, edits: edits)
        #expect(exported[path: Path.stepHeaders + ["X-Microsoft-OutputFormat"]] == "ogg-24khz-16bit-mono-opus")
    }

    @Test func styleEditsOnAStyledTemplate() throws {
        let styled = speak(
            "<voice name='zh-CN-XiaoxiaoNeural'><mstts:express-as styledegree='2' style='cheerful'>"
                + "<prosody pitch=\"+5%\">%@content&</prosody></mstts:express-as></voice>")
        let config = try imported(Fixture.sample(template: styled))

        var exported = TTSConfigExporter.exportObject(
            storedJSON: config.storedJSON, secret: nil, edits: ConfigEdits(style: .set("sad")))
        var azure = try #require(try importOne(exported).azure)
        #expect(azure.style == "sad" && azure.styleDegree == "2" && azure.pitch == "+5%")

        exported = TTSConfigExporter.exportObject(
            storedJSON: config.storedJSON, secret: nil, edits: ConfigEdits(style: .remove))
        azure = try #require(try importOne(exported).azure)
        #expect(azure.style == nil && azure.styleDegree == nil && azure.pitch == "+5%")
        #expect(exported[path: Path.template]?.stringValue?.contains("express-as") == false)
    }

    @Test func removingAStyleKeepsARole() throws {
        let styled = speak(
            "<voice name=\"zh-CN-XiaomoNeural\"><mstts:express-as role=\"Girl\" style=\"calm\" styledegree=\"0.5\">"
                + "%@content&</mstts:express-as></voice>")
        let config = try imported(Fixture.sample(template: styled))
        let exported = TTSConfigExporter.exportObject(
            storedJSON: config.storedJSON, secret: nil, edits: ConfigEdits(style: .remove))
        let azure = try #require(try importOne(exported).azure)
        #expect(azure.style == nil && azure.styleDegree == nil && azure.role == "Girl")
    }

    @Test func addingAStyleDeclaresTheNamespace() throws {
        let bare = "<speak version=\"1.0\" xml:lang=\"zh-CN\"><voice name=\"zh-CN-XiaoxiaoNeural\">"
            + "<prosody rate=\"+20%\">%@</prosody></voice></speak>"
        let config = try imported(Fixture.sample(template: bare))
        let exported = TTSConfigExporter.exportObject(
            storedJSON: config.storedJSON, secret: nil, edits: ConfigEdits(style: .set("news & <chat>")))
        #expect(exported[path: Path.template]?.stringValue ==
            "<speak xmlns:mstts=\"https://www.w3.org/2001/mstts\" version=\"1.0\" xml:lang=\"zh-CN\">"
            + "<voice name=\"zh-CN-XiaoxiaoNeural\"><mstts:express-as style=\"news &amp; &lt;chat&gt;\">"
            + "<prosody rate=\"+20%\">%@</prosody></mstts:express-as></voice></speak>")
        let azure = try #require(try importOne(exported).azure)
        #expect(azure.style == "news & <chat>" && azure.serverRate == "+20%")
    }

    @Test func voiceEditReplacesTheVoiceNamePlaceholder() throws {
        let json = try Fixture.sample(
            (Path.template, .string(speak("<voice name=\"%@voiceName&\">%@content&</voice>"))),
            (["voiceList"], [["name": "zh-CN-YunxiNeural", "display": "云希"], ["name": "zh-CN-XiaoyiNeural", "display": "晓伊"]]))
        let config = try imported(json)
        let exported = TTSConfigExporter.exportObject(
            storedJSON: config.storedJSON, secret: nil, edits: ConfigEdits(voice: "zh-CN-XiaoyiNeural"))
        let azure = try #require(try importOne(exported).azure)
        #expect(azure.voice == "zh-CN-XiaoyiNeural")
        #expect(azure.voiceChoices.count == 2)
        #expect(exported["voiceList"] == json["voiceList"])
    }

    @Test func templateEditsOnAPlainStringParam() throws {
        let template = try #require(try Fixture.sample()[path: Path.template])
        let config = try imported(Fixture.sample((Path.step + ["params", "text"], template)))
        let exported = TTSConfigExporter.exportObject(
            storedJSON: config.storedJSON, secret: nil, edits: ConfigEdits(voice: "en-US-AvaNeural"))
        #expect(exported[path: Path.step + ["params", "text"]]?.stringValue?.contains("name=\"en-US-AvaNeural\"") == true)
    }

    @Test func templateEditsLeaveOtherShapesAlone() throws {
        let other = try imported(Fixture.sample(template: "{\"input\":\"%@content&\"}"))
        let exported = TTSConfigExporter.exportObject(
            storedJSON: other.storedJSON, secret: nil, edits: ConfigEdits(name: "Renamed", voice: "x", style: .set("y")))
        #expect(exported[path: Path.template] == other.storedJSON[path: Path.template])
        #expect(exported["_TTSName"] == "Renamed")
    }

    // MARK: Configs created in HereBook

    @Test func ownConfigRoundTrips() throws {
        var config = styledConfig()
        config.maxRequestCharacters = 640
        config.legacyRatePercent = 0.25
        config.voiceChoices = [.init(name: "zh-CN-XiaoxiaoNeural", display: "晓晓")]
        let json = config.makeIReadNoteJSON(name: "My Azure", secret: "own-key", id: "ID-1", group: "Mine")
        let imported = try importOne(json)
        #expect(imported.id == "ID-1")
        #expect(imported.name == "My Azure")
        #expect(imported.group == "Mine")
        #expect(imported.secret == "own-key")
        var expected = config
        expected.userAgent = AzureRequestBuilder.defaultUserAgent
        #expect(imported.azure == expected)
    }

    /// design-2 §7.6: the regenerated JSON keeps the speaking language, so an edited
    /// config keeps it after it is written and read again.
    @Test func ownConfigKeepsItsSpeakingLanguage() throws {
        var config = styledConfig()
        config.voice = "zh-CN-XiaoxiaoMultilingualNeural"
        config.speakingLanguage = "zh-CN"
        config.serverRate = nil
        config.legacyRatePercent = 0.5
        let json = config.makeIReadNoteJSON(name: "Lang", secret: "own-key", id: "ID-2")
        #expect(json[path: Path.template]?.stringValue?.contains(
            "<mstts:express-as style=\"cheerful\" styledegree=\"2\" role=\"Girl\">"
                + "<lang xml:lang=\"zh-CN\"><prosody pitch=\"+5%\">%@content&</prosody></lang>") == true)
        let imported = try importOne(json)
        var expected = config
        expected.userAgent = AzureRequestBuilder.defaultUserAgent
        #expect(imported.azure == expected)
        #expect(imported.azure?.fingerprint == config.fingerprint)
    }

    @Test(arguments: [
        // Wrapped around the prosody element.
        "<voice name=\"zh-CN-XiaoxiaoMultilingualNeural\"><prosody rate=\"1.2\">%@content&</prosody></voice>",
        // Inside express-as.
        "<voice name=\"zh-CN-XiaoxiaoMultilingualNeural\"><mstts:express-as style=\"story\">%@content&</mstts:express-as></voice>",
        // Around everything inside the voice.
        "<voice name=\"zh-CN-XiaoxiaoMultilingualNeural\">%@content&</voice>",
        "<voice name=\"%@voiceName&\">%@</voice>",
    ])
    func speakingLanguageEditsRoundTripThroughTheImporter(voice: String) throws {
        var json = try Fixture.sample(template: speak(voice))
        if voice.contains("%@voiceName&") { json.set(["zh-CN-XiaoxiaoMultilingualNeural"], at: ["voiceList"]) }
        let original = try #require(try importOne(json).azure)
        #expect(original.speakingLanguage == nil)

        let set = TTSConfigExporter.exportObject(
            storedJSON: json, secret: nil, edits: ConfigEdits(speakingLanguage: .set("en-US")))
        let withLanguage = try #require(try importOne(set).azure)
        #expect(withLanguage.speakingLanguage == "en-US")
        var expected = original
        expected.speakingLanguage = "en-US"
        #expect(withLanguage == expected)

        let changed = TTSConfigExporter.exportObject(
            storedJSON: set, secret: nil, edits: ConfigEdits(speakingLanguage: .set("fr-FR")))
        #expect(try importOne(changed).azure?.speakingLanguage == "fr-FR")

        let removed = TTSConfigExporter.exportObject(storedJSON: changed, secret: nil, edits: ConfigEdits(speakingLanguage: .remove))
        #expect(try importOne(removed).azure == original)
    }

    @Test func ownConfigUsesTheFormatsFieldNames() throws {
        let json = plainConfig().makeIReadNoteJSON(name: "N", secret: nil)
        #expect(json["_ClassName"] == "JxdAdvCustomTTS")
        #expect(json["_TTSName"] == "N")
        #expect(json["_TTSConfigID"]?.stringValue?.isEmpty == false)
        #expect(json["maxWordCount"] == .string(String(RequestSize.defaultCharacters)))
        #expect(json["ratePercent"] == 0.5)
        #expect(json[path: Path.url] == "https://westus.tts.speech.microsoft.com/cognitiveservices/v1")
        #expect(json[path: Path.step + ["method"]] == 0)
        #expect(json[path: Path.step + ["parser", "playData"]] == "ResponseData")
        #expect(json[path: Path.step + ["httpConfigs", "customFormatParams"]] == "params[text]")
        #expect(json[path: Path.stepHeaders + ["Content-Type"]] == "application/ssml+xml")
        #expect(json[path: Path.template]?.stringValue ==
            "<speak version=\"1.0\" xmlns=\"http://www.w3.org/2001/10/synthesis\" xml:lang=\"zh-CN\">"
            + "<voice name=\"zh-CN-XiaoxiaoNeural\">%@content&</voice></speak>")
        // No secret given: the result is already in stored (redacted) form.
        #expect(json[path: Path.stepHeaders + ["Ocp-Apim-Subscription-Key"]] == .string(SecretRedaction.placeholder))
        #expect(SecretRedaction.redacted(json) == json)
        #expect(try importOne(json).secret == nil)
        // Two calls give two ids.
        #expect(plainConfig().makeIReadNoteJSON(name: "N", secret: nil)["_TTSConfigID"] != json["_TTSConfigID"])
    }

    @Test func ownChinaCloudConfigRoundTrips() throws {
        let config = AzureVoiceConfig(
            host: AzureVoiceConfig.host(forRegion: "chinanorth3", chinaCloud: true), region: "chinanorth3",
            voice: "zh-CN-YunyangNeural", userAgent: "HereBook")
        let imported = try importOne(config.makeIReadNoteJSON(name: "CN", secret: "k"))
        #expect(imported.azure?.host == "chinanorth3.tts.speech.azure.cn")
        #expect(imported.azure?.language == "zh-CN")
    }
}
