import Foundation
import Testing
import CoreModel

@Suite struct TextEncodingsTests {
    static let traditional = "這是一本用繁體中文寫的小說。從前有一座山，山裡有一座廟，廟裡有個老和尚在給小和尚講故事。"
    static let simplified = "这是一本用简体中文写的小说。从前有一座山，山里有一座庙，庙里有个老和尚在给小和尚讲故事。"

    /// Every Big5 byte pair is also a GB18030 one, so decoding alone cannot tell them apart.
    @Test func big5IsToldFromGB18030() throws {
        let big5 = try #require(Self.traditional.data(using: TextEncodings.big5))
        #expect(String(data: big5, encoding: TextEncodings.gb18030) != nil)
        #expect(TextEncodings.detectChinese(big5) == TextEncodings.big5HKSCS)
        let gb = try #require(Self.simplified.data(using: TextEncodings.gb18030))
        #expect(TextEncodings.detectChinese(gb) == TextEncodings.gb18030)
        // The sample starts at the line with the first non-ASCII byte.
        let prefixed = Data((String(repeating: "<p>ascii only</p>\n", count: 5_000)).utf8) + big5
        #expect(TextEncodings.detectChinese(prefixed) == TextEncodings.big5HKSCS)
        // A line longer than a sample before that byte still leaves the byte in the sample.
        let longLine = Data(String(repeating: "a", count: 70_000).utf8) + gb
        #expect(TextEncodings.detectChinese(longLine) == TextEncodings.gb18030)
    }

    @Test func nothingIsNeither() {
        #expect(TextEncodings.detectChinese(Data()) == nil)
    }
}
