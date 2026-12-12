import Foundation
import Testing
import TTSConfig
@testable import NovelHere

/// Extra Fields of an OpenAI-compatible voice's Advanced page (decision 96): the curly
/// quotes Smart Punctuation types become straight ones, and the text parses as before.
struct OpenAICompatibleOptionValuesTests {
    @Test func curlyDoubleQuotesBecomeStraight() {
        let typed = "{\u{201C}language\u{201D}: \u{201E}English\u{201F}}"
        let straight = OpenAICompatibleOptionValues.straightQuotes(typed)
        #expect(straight == #"{"language": "English"}"#)
        #expect(straight.count == typed.count)
        #expect(OpenAICompatibleOptionValues.extraFields(from: straight) == .success(["language": .string("English")]))
    }

    @Test func otherTextIsLeftAlone() {
        let text = #"{"instructions": "It’s a ‘calm’ «voice»"}"#
        #expect(OpenAICompatibleOptionValues.straightQuotes(text) == text)
    }

    @Test func theFixedMembersAreRefused() {
        #expect(OpenAICompatibleOptionValues.extraFields(from: #"{"speed": 2}"#) == .failure(.fixedField("speed")))
        #expect(OpenAICompatibleOptionValues.extraFields(from: "[1]") == .failure(.notAnObject))
        #expect(OpenAICompatibleOptionValues.extraFields(from: "{\u{201C}a\u{201D}: 1}") == .failure(.notJSON))
        #expect(OpenAICompatibleOptionValues.extraFields(from: "  ") == .success([:]))
    }

    /// Later Requests stays on its 50-character grid below the API's 4,096 (decision 100):
    /// the step down from 4,096 is 4,050, not 4,000.
    @Test func laterRequestsStayOnTheGrid() {
        #expect(OpenAICompatibleOptionValues.laterRequestSize(snapping: 4_046) == 4_050)
        #expect(OpenAICompatibleOptionValues.laterRequestSize(snapping: 4_050) == 4_050)
        #expect(OpenAICompatibleOptionValues.laterRequestSize(snapping: 4_000) == 4_000)
        #expect(OpenAICompatibleOptionValues.laterRequestSize(snapping: 4_096) == 4_096)
        #expect(OpenAICompatibleOptionValues.laterRequestSize(snapping: 4_100) == 4_096)
        #expect(OpenAICompatibleOptionValues.laterRequestSize(snapping: 1_234) == 1_250)
    }
}
