import Foundation
import Testing
@testable import TTSConfig

/// Collects the text and voice name of an SSML document, proving it is well-formed XML.
private final class SSMLReader: NSObject, XMLParserDelegate {
    var text = ""
    var elements: [String] = []
    var attributes: [String: [String: String]] = [:]

    static func read(_ ssml: String) -> SSMLReader? {
        let reader = SSMLReader()
        let parser = XMLParser(data: Data(ssml.utf8))
        parser.delegate = reader
        return parser.parse() ? reader : nil
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        elements.append(elementName)
        attributes[elementName] = attributeDict
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
}

@Suite struct SSMLBuilderTests {
    let builder = SSMLBuilder()

    @Test func plainConfigSendsOnlySpeakAndVoice() {
        #expect(builder.ssml(for: "你好，世界。", config: plainConfig()) ==
            "<speak version=\"1.0\" xmlns=\"http://www.w3.org/2001/10/synthesis\" xml:lang=\"zh-CN\">"
            + "<voice name=\"zh-CN-XiaoxiaoNeural\">你好，世界。</voice></speak>")
    }

    @Test func sampleConfigProducesTheExpectedRequestBody() throws {
        let azure = try #require(try TTSConfigImporter.importConfigs(from: Fixture.sampleData()).first?.azure)
        #expect(builder.ssml(for: "第一章 A&B", config: azure) ==
            "<speak version=\"1.0\" xmlns=\"http://www.w3.org/2001/10/synthesis\" xml:lang=\"zh-CN\">"
            + "<voice name=\"zh-CN-XiaoxiaoMultilingualNeural\">第一章 A&amp;B</voice></speak>")
    }

    @Test func wrappersOnlyWhenConfigured() {
        #expect(builder.ssml(for: "你好", config: styledConfig()) ==
            "<speak version=\"1.0\" xmlns=\"http://www.w3.org/2001/10/synthesis\" "
            + "xmlns:mstts=\"https://www.w3.org/2001/mstts\" xml:lang=\"zh-CN\">"
            + "<voice name=\"zh-CN-XiaoxiaoNeural\">"
            + "<mstts:express-as style=\"cheerful\" styledegree=\"2\" role=\"Girl\">"
            + "<prosody pitch=\"+5%\" rate=\"+10%\">你好</prosody>"
            + "</mstts:express-as></voice></speak>")

        var pitchOnly = plainConfig()
        pitchOnly.pitch = "-2st"
        let pitched = builder.ssml(for: "你好", config: pitchOnly)
        #expect(pitched.contains("<voice name=\"zh-CN-XiaoxiaoNeural\"><prosody pitch=\"-2st\">你好</prosody></voice>"))
        #expect(!pitched.contains("mstts"))

        var styleOnly = plainConfig()
        styleOnly.style = "chat"
        let chat = builder.ssml(for: "你好", config: styleOnly)
        #expect(chat.contains("<mstts:express-as style=\"chat\">你好</mstts:express-as>"))
        #expect(chat.contains("xmlns:mstts=") && !chat.contains("prosody"))

        // A degree without a style has nothing to apply to.
        var degreeOnly = plainConfig()
        degreeOnly.styleDegree = "2"
        #expect(!builder.ssml(for: "你好", config: degreeOnly).contains("mstts"))

        var roleOnly = plainConfig()
        roleOnly.role = "Boy"
        #expect(builder.ssml(for: "你好", config: roleOnly).contains("<mstts:express-as role=\"Boy\">你好</mstts:express-as>"))
    }

    @Test func voiceOverride() {
        let ssml = builder.ssml(for: "Hi", config: plainConfig(), voiceOverride: "en-US-AvaNeural")
        #expect(ssml.contains("<voice name=\"en-US-AvaNeural\">Hi</voice>"))
        #expect(ssml.contains("xml:lang=\"zh-CN\""))
        #expect(builder.ssml(for: "Hi", config: plainConfig(), voiceOverride: " ").contains("zh-CN-XiaoxiaoNeural"))
    }

    @Test func languageFallsBackToTheVoiceLocale() {
        let config = AzureVoiceConfig(region: "westus", voice: "en-GB-SoniaNeural")
        #expect(builder.ssml(for: "Hi", config: config).contains("xml:lang=\"en-GB\""))
        let odd = AzureVoiceConfig(region: "westus", voice: "custom")
        #expect(builder.ssml(for: "Hi", config: odd).contains("xml:lang=\"en-US\""))
    }

    @Test func escapesMarkupCharacters() {
        #expect(SSMLBuilder.escape("a & b < c > d \"e\" 'f'") == "a &amp; b &lt; c &gt; d &quot;e&quot; &apos;f&apos;")
        #expect(SSMLBuilder.escape("&amp;") == "&amp;amp;")
        #expect(SSMLBuilder.escape("</voice><voice name=\"x\">") == "&lt;/voice&gt;&lt;voice name=&quot;x&quot;&gt;")
        #expect(SSMLBuilder.escape("“引号”…——《书》") == "“引号”…——《书》")
    }

    @Test func removesCharactersXMLForbids() {
        var raw = "a"
        for value in Array(0x00...0x1F) + [0xFFFE, 0xFFFF, 0xFFFC, 0xFFFD] {
            raw.unicodeScalars.append(Unicode.Scalar(UInt32(value))!)
        }
        raw += "b"
        // Tab, line feed and carriage return are legal XML and stay.
        #expect(SSMLBuilder.escape(raw).unicodeScalars.map(\.value) == [0x61, 0x09, 0x0A, 0x0D, 0x62])
    }

    @Test func unpairedSurrogatesNeverReachTheRequest() {
        let units: [UInt16] = [0x4F60, 0xD83D, 0x597D, 0xDC00, 0x21]
        let text = String(decoding: units, as: UTF16.self)
        #expect(SSMLBuilder.escape(text) == "你好!")
        let paired = String(decoding: [0xD83D, 0xDE00] as [UInt16], as: UTF16.self)
        #expect(SSMLBuilder.escape(paired) == "😀")
    }

    @Test func hostileTextStaysInsideTheVoiceElement() throws {
        let text = "x</voice></speak><speak>&lt; \u{0}\u{1B}[0m \"q\" 'a' ]]> <!-- c --> \u{FFFC}图\n第二段\t完"
        let ssml = builder.ssml(for: text, config: styledConfig())
        let reader = try #require(SSMLReader.read(ssml))
        #expect(reader.elements == ["speak", "voice", "mstts:express-as", "prosody"])
        #expect(reader.text == "x</voice></speak><speak>&lt; [0m \"q\" 'a' ]]> <!-- c --> 图\n第二段\t完")
    }

    @Test func attributeValuesAreEscaped() throws {
        var config = plainConfig(voice: "a\"><x y=\"")
        config.style = "s'&<"
        config.language = "zh\"CN"
        let reader = try #require(SSMLReader.read(builder.ssml(for: "t", config: config)))
        #expect(reader.elements == ["speak", "voice", "mstts:express-as"])
        #expect(reader.attributes["voice"]?["name"] == "a\"><x y=\"")
        #expect(reader.attributes["mstts:express-as"]?["style"] == "s'&<")
        #expect(reader.attributes["speak"]?["xml:lang"] == "zh\"CN")
    }

    @Test(arguments: ["你好", "a", "7", "…… 三", "Ⅳ", "½", "é", "한", "こ", "١", "(a)"])
    func speakable(text: String) {
        #expect(SSMLBuilder.hasSpeakableContent(text))
    }

    @Test(arguments: ["", " ", "\n\t\u{3000}", "……", "——", "！？。", "\"'()[]", "***", "\u{FFFC}", "😀", "+-=", "\u{0301}"])
    func notSpeakable(text: String) {
        #expect(!SSMLBuilder.hasSpeakableContent(text))
    }
}
