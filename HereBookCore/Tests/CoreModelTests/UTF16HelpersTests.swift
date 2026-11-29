import Foundation
import Testing
import CoreModel

@Suite struct UTF16HelpersTests {
    private let text = "a😀中"   // units: a | D83D DE00 | 中

    @Test func convertsValidRanges() throws {
        #expect(text.substring(utf16Range: 1..<3) == "😀")
        #expect(text.substring(utf16Range: 0..<4) == "a😀中")
        #expect(text.substring(utf16Range: 4..<4) == "")
        let range = try #require(text.range(forUTF16Range: 3..<4))
        #expect(text[range] == "中")
        #expect(text.index(atUTF16Offset: 0) == text.startIndex)
        #expect(text.index(atUTF16Offset: 4) == text.endIndex)
    }

    @Test func rejectsOutOfBoundsAndMidSurrogateOffsets() {
        #expect(text.index(atUTF16Offset: 2) == nil)
        #expect(text.index(atUTF16Offset: -1) == nil)
        #expect(text.index(atUTF16Offset: 5) == nil)
        #expect(text.range(forUTF16Range: 0..<2) == nil)
        #expect(text.range(forUTF16Range: 2..<4) == nil)
        #expect(text.substring(utf16Range: 0..<5) == nil)
        #expect("".substring(utf16Range: 0..<1) == nil)
    }

    @Test func clampsOffsets() {
        #expect(text.clampedUTF16Offset(-5) == 0)
        #expect(text.clampedUTF16Offset(1) == 1)
        #expect(text.clampedUTF16Offset(2) == 1)
        #expect(text.clampedUTF16Offset(99) == 4)
        #expect("".clampedUTF16Offset(3) == 0)
    }

    @Test func worksOnBridgedStrings() {
        let bridged = NSString(string: "é😀x") as String
        #expect(bridged.substring(utf16Range: 1..<3) == "😀")
        #expect(bridged.index(atUTF16Offset: 2) == nil)
    }

    @Test func fixturesDirectoryIsBundled() throws {
        let url = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        #expect(FileManager.default.fileExists(atPath: url.appendingPathComponent("placeholder.txt").path))
    }
}
