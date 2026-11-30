import Foundation
import Testing
@testable import TTSConfig

@Suite struct BillableCounterTests {
    let plain = plainConfig()

    @Test func latinTextCountsOnePerCharacter() {
        #expect(BillableCounter.count(text: "Hello, world!", config: plain) == 13)
        #expect(BillableCounter.count(text: "", config: plain) == 0)
        #expect(BillableCounter.count(text: "a b\nc", config: plain) == 5)
    }

    @Test func chineseCountsTwo() {
        // 你 好 = 4, ", world!" = 8
        #expect(BillableCounter.count(text: "你好, world!", config: plain) == 12)
        // 5 ideographs
        #expect(BillableCounter.count(text: "天才俱乐部", config: plain) == 10)
        // Extension B ideograph (one scalar, two UTF-16 units) and 〇
        #expect(BillableCounter.count(text: "𠀀〇", config: plain) == 4)
    }

    @Test func kanaAndHangulCountTwo() {
        #expect(BillableCounter.count(text: "こんにちは", config: plain) == 10)
        #expect(BillableCounter.count(text: "カタカナ", config: plain) == 8)
        #expect(BillableCounter.count(text: "안녕", config: plain) == 4)
        #expect(BillableCounter.count(text: "ㄅㄆ", config: plain) == 4)
    }

    @Test func fullWidthPunctuationIsAParameter() {
        // 4 ideographs = 8, plus "，" and "。"
        #expect(BillableCounter.count(text: "你好，世界。", config: plain) == 12)
        #expect(BillableCounter.count(text: "你好，世界。", config: plain, fullWidthPunctuationCountsDouble: true) == 12)
        #expect(BillableCounter.count(text: "你好，世界。", config: plain, fullWidthPunctuationCountsDouble: false) == 10)
        // 《 》 、 ！ ？ ： ； （ ） and the ideographic space
        #expect(BillableCounter.count(text: "《》、！？：；（）\u{3000}", config: plain) == 20)
        #expect(BillableCounter.count(text: "《》、！？：；（）\u{3000}", config: plain, fullWidthPunctuationCountsDouble: false) == 10)
        // Full-width letters and digits follow the same switch.
        #expect(BillableCounter.count(text: "Ａ１", config: plain) == 4)
        #expect(BillableCounter.count(text: "Ａ１", config: plain, fullWidthPunctuationCountsDouble: false) == 2)
    }

    @Test func sharedPunctuationCountsOnce() {
        // Curly quotes, ellipsis and em dash are not full-width forms: 1 + 2 + 1 + 1 + 1 + 1
        #expect(BillableCounter.count(text: "“你”…——", config: plain) == 7)
        #expect(BillableCounter.count(text: "“你”…——", config: plain, fullWidthPunctuationCountsDouble: false) == 7)
        #expect(BillableCounter.count(text: "😀", config: plain) == 1)
    }

    @Test func escapedTextIsCountedAsSent() {
        // A &amp; B &lt; C  ->  1 + 5 + 1 + 4 + 1
        #expect(BillableCounter.count(text: "A&B<C", config: plain) == 12)
        // &quot; and &apos; are 6 each, &gt; is 4
        #expect(BillableCounter.count(text: "\"'>", config: plain) == 16)
    }

    @Test func removedCharactersAreNotCounted() {
        #expect(BillableCounter.count(text: "a\u{FFFC}b\u{1}\u{0}", config: plain) == 2)
    }

    @Test func wrapperMarkupIsCountedOnEveryRequest() {
        var config = plainConfig()
        config.style = "cheerful"
        config.pitch = "+5%"
        // <mstts:express-as style="cheerful"> 35 + <prosody pitch="+5%"> 21
        // + </prosody> 10 + </mstts:express-as> 19 = 85, text 你好 = 4
        #expect(BillableCounter.count(text: "你好", config: config) == 89)
        #expect(BillableCounter.count(text: "", config: config) == 85)

        var rateOnly = plainConfig()
        rateOnly.serverRate = "+10%"
        // <prosody rate="+10%"> 21 + </prosody> 10
        #expect(BillableCounter.count(text: "abc", config: rateOnly) == 34)
    }

    /// design-2 §1.3 and §7.6: the speed costs 31 characters a request, the speaking
    /// language 30, and a Fixed Speed voice pays for no prosody.
    @Test func theRateAddsThirtyOneAndTheLanguageThirty() {
        let base = BillableCounter.count(text: "你好", config: plain)
        var fast = plainConfig()
        fast.serverRate = "1.35"
        // <prosody rate="1.35"> 21 + </prosody> 10
        #expect(BillableCounter.count(text: "你好", config: fast) == base + 31)
        var language = plainConfig(voice: "zh-CN-XiaoxiaoMultilingualNeural")
        language.speakingLanguage = "zh-CN"
        // <lang xml:lang="zh-CN"> 23 + </lang> 7
        #expect(BillableCounter.count(text: "你好", config: language) == base + 30)
        language.serverRate = "1.35"
        #expect(BillableCounter.count(text: "你好", config: language) == base + 61)

        var fixed = plainConfig(voice: "zh-CN-Bo:MAI-Voice-2")
        fixed.serverRate = "1.35"
        fixed.pitch = "+10%"
        #expect(BillableCounter.count(text: "你好", config: fixed) == base)
    }

    @Test func speakAndVoiceTagsAreFree() {
        // A longer voice name or language changes the request but not the count.
        let long = AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoMultilingualNeural", language: "zh-CN")
        #expect(BillableCounter.count(text: "你好", config: long) == BillableCounter.count(text: "你好", config: plain))
        #expect(BillableCounter.count(text: "你好", config: plain) == 4)
    }

    @Test func countMatchesWhatTheBuilderPutsInsideVoice() throws {
        var config = styledConfig()
        config.speakingLanguage = "zh-CN"
        let text = "“A&B”，他说：<好>…… 123"
        let ssml = SSMLBuilder().ssml(for: text, config: config)
        let start = try #require(ssml.range(of: "<voice name=\"zh-CN-XiaoxiaoNeural\">")).upperBound
        let end = try #require(ssml.range(of: "</voice>", options: .backwards)).lowerBound
        #expect(BillableCounter.count(text: text, config: config)
            == BillableCounter.count(voiceContent: String(ssml[start..<end])))
    }

    @Test func aFullSizeRequest() {
        // 700 ideographs, the request size of the sample config.
        let text = String(repeating: "字", count: 700)
        #expect(BillableCounter.count(text: text, config: plain) == 1400)
    }
}
