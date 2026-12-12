import CoreModel
import Foundation
import Observation
import SwiftUI
import Testing
@testable import NovelHere

/// The appearance sheet's Book Formatting switch (decision 70): it hands the reader the
/// appearance with the book's formatting alone changed, and its words are in the catalog
/// with their Chinese and a comment for translators.
struct BookFormattingSwitchTests {
    /// What the sheet's switch is bound to, on a reader that records what it is given.
    @Test func theSwitchChangesTheBookFormattingAlone() {
        let reader = RecordingReader()
        let start = ReaderAppearance(fontSize: 23, indentsFirstLine: false, justifies: false, pageTurn: .scroll)
        reader.setAppearance(start)
        let isOn = reader.appearanceSetting(\.showsBookFormatting)
        #expect(isOn.wrappedValue)

        isOn.wrappedValue = false

        var off = start
        off.showsBookFormatting = false
        #expect(reader.given == [start, off])
        #expect(!isOn.wrappedValue)
        isOn.wrappedValue = true
        #expect(reader.appearance == start)
    }

    @Test func theWordsHaveTheirChineseAndAComment() throws {
        let words = [
            "Book Formatting": "原书样式",
            "Colors, sizes and set-off text from the book, fitted to the theme.":
                "使用原书的颜色、字号和版式，并按主题调整，保持清晰易读。",
        ]
        let path = try #require(Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        for (english, chinese) in words {
            #expect(bundle.localizedString(forKey: english, value: "\u{0}", table: nil) == chinese)
        }
        // The source catalog, beside the tests in the repository (the simulator reads the
        // Mac's files).
        let catalog = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("NovelHere/Localizable.xcstrings")
        let data = try Data(contentsOf: catalog)
        let strings = try #require((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["strings"] as? [String: Any])
        for english in words.keys {
            let entry = try #require(strings[english] as? [String: Any], "\(english)")
            #expect(!((entry["comment"] as? String) ?? "").isEmpty, "\(english)")
        }
    }
}

/// A reader that keeps every appearance it is given.
@Observable private final class RecordingReader: ReaderNavigating {
    let bookID = "book"
    private(set) var appearance = ReaderAppearance()
    private(set) var given: [ReaderAppearance] = []
    var currentStoredPosition: TextPosition { TextPosition(chapterIndex: 0) }
    var textVersion: Int { 0 }
    var isBookmarkedHere: Bool { false }

    func setAppearance(_ appearance: ReaderAppearance) {
        self.appearance = appearance
        given.append(appearance)
    }

    func jump(to position: TextPosition, mark: Range<Int>?) {}

    func jump(toStored position: TextPosition) {}

    func toggleBookmarkHere() async {}
}
