import Foundation
import Testing
@testable import TTSConfig

/// Runs `body` on a thread with the 512 KB stack that Tasks and background queues get.
func onSmallStack<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        let thread = Thread { continuation.resume(returning: body()) }
        thread.stackSize = 512 * 1024
        thread.start()
    }
}

/// Input built to exhaust the stack must be turned away, not crash the app.
@Suite struct HostileInputTests {
    private static func nested(open: String, close: String, depth: Int) -> Data {
        Data((String(repeating: open, count: depth) + String(repeating: close, count: depth)).utf8)
    }

    private static func parseError(_ data: Data) -> JSONParseError? {
        do throws(JSONParseError) {
            _ = try JSONValue.parse(data)
            return nil
        } catch {
            return error
        }
    }

    @Test(arguments: [100, 300, 400, 511, 600, 100_000])
    func deeplyNestedArrays(depth: Int) async {
        let data = Self.nested(open: "[", close: "]", depth: depth)
        let error = await onSmallStack { Self.parseError(data) }
        #expect(error == .invalidJSON)
    }

    @Test(arguments: [100, 200, 300, 500])
    func deeplyNestedObjects(depth: Int) async {
        let data = Data((String(repeating: "{\"a\":", count: depth) + "1" + String(repeating: "}", count: depth)).utf8)
        let error = await onSmallStack { Self.parseError(data) }
        #expect(error == .invalidJSON)
    }

    @Test func lenientSyntaxCannotHideTheNesting() async {
        // Comments and single-quoted strings (the JSON5 second attempt) around the brackets.
        let deep = String(repeating: "[", count: 400) + String(repeating: "]", count: 400)
        for text in ["// it's\n\(deep)", "/* ' */ \(deep)", "['a\\'', \(deep)]", "{'k': \(deep)}"] {
            let data = Data(text.utf8)
            let failed = await onSmallStack { (try? JSONValue.parse(data)) == nil }
            #expect(failed, "\(text.prefix(12))")
        }
    }

    @Test func ordinaryNestingStillParses() throws {
        let data = Self.nested(open: "[", close: "]", depth: JSONValue.maxNestingDepth)
        var value = try JSONValue.parse(data)
        var depth = 0
        while let inner = value.arrayValue { depth += 1; value = inner.first ?? .null }
        #expect(depth == JSONValue.maxNestingDepth)
        #expect(throws: JSONParseError.invalidJSON) {
            try JSONValue.parse(Self.nested(open: "[", close: "]", depth: JSONValue.maxNestingDepth + 1))
        }
    }

    @Test func oversizedInputIsRejectedBeforeDecoding() {
        let data = Data("[\"".utf8) + Data(repeating: 0x61, count: JSONValue.maxInputBytes) + Data("\"]".utf8)
        #expect(throws: JSONParseError.invalidJSON) { try JSONValue.parse(data) }
    }

    @Test(arguments: [9, 200, 3_000, 40_000])
    func deeplyNestedTemplate(depth: Int) async throws {
        let template = speak(
            "<voice name=\"zh-CN-XiaoxiaoNeural\">" + String(repeating: "<prosody>", count: depth)
                + "%@content&" + String(repeating: "</prosody>", count: depth) + "</voice>")
        let data = try Fixture.sample(template: template).serialized()
        let reason = await onSmallStack { (try? JSONValue.parse(data)).flatMap { StoredConfigReader.classify($0).unsupportedReason } }
        guard case .unsupportedSSML = reason else {
            Issue.record("expected unsupportedSSML, got \(String(describing: reason))")
            return
        }
    }
}

/// Rows the native provider would read as saying something else must not be classified as Azure.
@Suite struct SilentChangeTests {
    @Test func attributesOnVoiceOtherThanTheName() throws {
        let template = speak("<voice name=\"zh-CN-XiaoxiaoNeural\" effect=\"eq_car\">%@content&</voice>")
        let reason = try readStored(Fixture.sample(template: template)).unsupportedReason
        #expect(reason == .unsupportedSSML("<voice effect=>"))
    }

    @Test func unknownAttributesOnSpeak() throws {
        let odd = speak("<voice name=\"zh-CN-XiaoxiaoNeural\">%@content&</voice>", attributes: "xml:lang=\"zh-CN\" onlangfailure=\"x\"")
        #expect(try readStored(Fixture.sample(template: odd)).unsupportedReason == .unsupportedSSML("<speak onlangfailure=>"))
        // Namespace declarations change nothing and are common in generated templates.
        let fine = speak(
            "<voice name=\"zh-CN-XiaoxiaoNeural\">%@content&</voice>",
            attributes: "xml:lang=\"zh-CN\" xmlns:emo=\"http://www.w3.org/2009/10/emotionml\"")
        #expect(try readStored(Fixture.sample(template: fine)).azure != nil)
    }

    @Test(arguments: [
        "@dyn:\np=def:重庆@=>虫庆|单于@=>缠于;\ntxt=keyword.jxd_executeRegexRules:p;",
        "@dyn:\np=def:重庆 @=>虫庆;\ntxt=keyword.jxd_executeRegexRules:p;",
        "@dyn:\np=def:&|\\<|长 @=>;\ntxt=keyword.jxd_executeRegexRules:p;",
        "@dyn:\np=def:[a-z]+ @=>;\ntxt=keyword.jxd_executeRegexRules:p;",
        "@dyn:\np=def:.* @=>;\ntxt=keyword.jxd_executeRegexRules:p;",
        "@dyn:\np=def:\\d @=>;\ntxt=keyword.jxd_executeRegexRules:p;",
        "@dyn:\np=def:&;\ntxt=keyword.jxd_executeRegexRules:p;",
    ])
    func scriptsThatRewriteRealTextAreNotTheSanitizer(script: String) throws {
        #expect(DynScript.recognize(script) == nil)
        #expect(try readStored(Fixture.sample((Path.script, .string(script)))).unsupportedReason == .unrecognizedDynScript)
    }
}
