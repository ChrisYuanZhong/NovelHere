import Foundation
import Testing
@testable import TTSConfig

@Suite struct UnsupportedConfigTests {
    private func reason(_ json: JSONValue) throws -> UnsupportedReason? {
        let imported = try importOne(json)
        // Unsupported configs are still returned whole, with the secret taken out.
        #expect(imported.name == json["_TTSName"]?.stringValue)
        #expect(!String(decoding: imported.storedJSON.serialized(), as: UTF8.self).contains(Fixture.fakeKey))
        if imported.unsupportedReason != nil { #expect(imported.azure == nil) }
        return imported.unsupportedReason
    }

    private func isMalformed(_ reason: UnsupportedReason?) -> Bool {
        if case .malformed = reason { true } else { false }
    }

    private func isUnsupportedSSML(_ reason: UnsupportedReason?) -> Bool {
        if case .unsupportedSSML = reason { true } else { false }
    }

    @Test func wrongClassName() throws {
        #expect(try reason(Fixture.sample((["_ClassName"], "JxdOtherTTS"))) == .wrongClassName)
        #expect(try reason(Fixture.sample((["_ClassName"], nil))) == .wrongClassName)
        let unrelated: JSONValue = ["_TTSName": "x", "hello": "world"]
        #expect(try reason(unrelated) == .wrongClassName)
    }

    @Test func malformed() throws {
        #expect(isMalformed(try reason(Fixture.sample((["ttsHandles"], nil)))))
        #expect(isMalformed(try reason(Fixture.sample((["ttsHandles"], [])))))
        #expect(isMalformed(try reason(Fixture.sample((["ttsHandles"], ["text"])))))
        #expect(isMalformed(try reason(Fixture.sample((Path.url, nil)))))
        #expect(isMalformed(try reason(Fixture.sample((Path.url, "")))))
        #expect(isMalformed(try reason(Fixture.sample((Path.url, "westus tts"))))) 
        #expect(isMalformed(try reason(Fixture.sample((Path.step + ["params"], nil)))))
        #expect(isMalformed(try reason(Fixture.sample((Path.step + ["params", "text"], 5)))))
        #expect(isMalformed(try reason(Fixture.sample((Path.step + ["params", "text"], [1, 2])))))
        #expect(isMalformed(try reason(Fixture.sample((Path.step + ["httpConfigs", "customFormatParams"], "params[body]")))))
        #expect(isMalformed(try reason(Fixture.sample((Path.step + ["httpConfigs", "customFormatParams"], "text")))))
        let twoParamsNoHint = try Fixture.sample(
            (Path.step + ["params", "extra"], "1"), (Path.step + ["httpConfigs", "customFormatParams"], nil))
        #expect(isMalformed(try reason(twoParamsNoHint)))
        let placeholderWithoutList = try Fixture.sample(
            template: speak("<voice name=\"%@voiceName&\">%@content&</voice>"))
        #expect(isMalformed(try reason(placeholderWithoutList)))
    }

    @Test func multipleSteps() throws {
        let step = try #require(try Fixture.sample()[path: Path.step])
        #expect(try reason(Fixture.sample((["ttsHandles"], [step, step]))) == .multipleSteps)
    }

    @Test func loginRequired() throws {
        #expect(try reason(Fixture.sample((["loginUrl"], "https://example.com/login"))) == .loginRequired)
        #expect(try reason(Fixture.sample((Path.step + ["loginUrl"], "https://example.com/login"))) == .loginRequired)
    }

    @Test func webView() throws {
        #expect(try reason(Fixture.sample((Path.step + ["requestByWebView"], 1))) == .webView)
        #expect(try reason(Fixture.sample((Path.step + ["requestByWebView"], true))) == .webView)
        #expect(try reason(Fixture.sample((["requestByWebView"], 1))) == .webView)
    }

    @Test func plainHTTPIsRejected() throws {
        let http = "http://westus.tts.speech.microsoft.com/cognitiveservices/v1"
        #expect(try reason(Fixture.sample((Path.url, .string(http)))) == .nonHTTPS)
        let socket = "wss://westus.tts.speech.microsoft.com/cognitiveservices/websocket/v1"
        #expect(try reason(Fixture.sample((Path.url, .string(socket)))) == .nonHTTPS)
        #expect(try reason(Fixture.sample((Path.url, "http://tts.example.com/speak"))) == .nonHTTPS)
    }

    @Test(arguments: [
        "https://api.example.com/cognitiveservices/v1",
        "https://westus.tts.speech.microsoft.com.example.com/cognitiveservices/v1",
        "https://tts.speech.microsoft.com/cognitiveservices/v1",
        "https://a.b.tts.speech.microsoft.com/cognitiveservices/v1",
        "https://westus.stt.speech.microsoft.com/cognitiveservices/v1",
        "https://westus.tts.speech.azure.com/cognitiveservices/v1",
        "https://example.com/?x=westus.tts.speech.microsoft.com",
        "https://westus.tts.speech.microsoft.com@example.com/cognitiveservices/v1",
    ])
    func notAzureHost(url: String) throws {
        #expect(try reason(Fixture.sample((Path.url, .string(url)))) == .notAzureHost)
    }

    @Test(arguments: [
        "https://westus.tts.speech.microsoft.com/cognitiveservices/v2",
        "https://westus.tts.speech.microsoft.com/cognitiveservices/voices/list",
        "https://westus.tts.speech.microsoft.com/",
        "https://westus.tts.speech.microsoft.com:8443/cognitiveservices/v1",
        "https://westus.tts.speech.microsoft.com/cognitiveservices/v1?deploymentId=abc",
        "https://user:pw@westus.tts.speech.microsoft.com/cognitiveservices/v1",
    ])
    func notAzureEndpoint(url: String) throws {
        #expect(try reason(Fixture.sample((Path.url, .string(url)))) == .notAzureEndpoint)
    }

    @Test func notPOST() throws {
        #expect(try reason(Fixture.sample((Path.step + ["method"], 1))) == .notPOST)
    }

    @Test func parserNotDirectAudio() throws {
        #expect(try reason(Fixture.sample((Path.step + ["parser", "playData"], "@json:$.data.audio"))) == .parserNotDirectAudio)
        #expect(try reason(Fixture.sample((Path.step + ["parser"], "ResponseData"))) == .parserNotDirectAudio)
        // Absent parser or absent playData is fine.
        #expect(try reason(Fixture.sample((Path.step + ["parser"], nil))) == nil)
        #expect(try reason(Fixture.sample((Path.step + ["parser"], [:]))) == nil)
    }

    @Test func unrecognizedDynScript() throws {
        #expect(try reason(Fixture.sample((Path.script, "@dyn:\nsign=keyword.md5;"))) == .unrecognizedDynScript)
        #expect(try reason(Fixture.sample((Path.script, "prefix text"))) == .unrecognizedDynScript)
        let template = try #require(try Fixture.sample()[path: Path.template])
        let script = try #require(try Fixture.sample()[path: Path.script])
        #expect(try reason(Fixture.sample((Path.step + ["params", "text"], script))) == .unrecognizedDynScript)
        #expect(try reason(Fixture.sample((Path.step + ["params", "text"], [script, script, template]))) == .unrecognizedDynScript)
        #expect(try reason(Fixture.sample((Path.step + ["params", "text"], [script, script]))) == .unrecognizedDynScript)
    }

    @Test func notSSML() throws {
        #expect(try reason(Fixture.sample(template: "{\"input\":\"%@content&\",\"voice\":\"alloy\"}")) == .notSSML)
        #expect(try reason(Fixture.sample(template: "%@content&")) == .notSSML)
        #expect(try reason(Fixture.sample(template: "<speak><voice name=\"a\">%@content&</speak>")) == .notSSML)
        #expect(try reason(Fixture.sample(template: "<root><speak><voice name=\"a\">%@</voice></speak></root>")) == .notSSML)
    }

    @Test(arguments: [
        "<voice name=\"a\">%@content&</voice><voice name=\"b\">%@content&</voice>",
        "<voice name=\"a\">%@content&</voice><voice name=\"b\">fixed</voice>",
        "<voice name=\"a\"><break time=\"200ms\"/>%@content&</voice>",
        // A speaking language is supported (design-2 §7.6); other attributes on it are not.
        "<voice name=\"a\"><lang xml:lang=\"en-US\" volume=\"+20%\">%@content&</lang></voice>",
        "<voice name=\"a\"><prosody volume=\"+20%\">%@content&</prosody></voice>",
        "<voice name=\"a\"><mstts:express-as type=\"chat\">%@content&</mstts:express-as></voice>",
        "<voice name=\"a\"><prosody rate=\"+5%\"><prosody pitch=\"+5%\">%@content&</prosody></prosody></voice>",
        "<voice name=\"a\">Chapter: %@content&</voice>",
        "<voice>%@content&</voice>",
        "<voice name=\"zh-CN-%@voiceName&\">%@content&</voice>",
        "<voice name=\"a\"><prosody rate=\"%@\">text</prosody></voice>",
        "<mstts:backgroundaudio src=\"https://example.com/a.mp3\"/><voice name=\"a\">%@content&</voice>",
        "%@content&",
    ])
    func unsupportedSSML(inner: String) throws {
        #expect(isUnsupportedSSML(try reason(Fixture.sample(template: speak(inner)))))
    }

    @Test func unknownPlaceholder() throws {
        let template = speak("<voice name=\"a\"><prosody rate=\"%@rate&\">%@content&</prosody></voice>")
        #expect(try reason(Fixture.sample(template: template)) == .unknownPlaceholder("rate"))
    }

    @Test func noTextPlaceholder() throws {
        #expect(try reason(Fixture.sample(template: speak("<voice name=\"a\">fixed text</voice>"))) == .noTextPlaceholder)
    }

    @Test func firstProblemInAFixedOrderIsReported() throws {
        // Several things wrong at once: the report does not depend on dictionary order.
        let json = try Fixture.sample(
            (["loginUrl"], "https://example.com/login"), (Path.url, "http://example.com/tts"),
            (Path.step + ["method"], 1))
        for _ in 0..<5 { #expect(try reason(json) == .loginRequired) }
    }
}
