import Foundation
import ReaderFonts
import Testing
@testable import NovelHere

/// Swiping away one face of a TTC or OTC collection deletes its file, and so every face in
/// it: the list asks first, counting the faces that go (Q42).
@MainActor
struct FontCollectionRemovalTests {
    static func face(_ name: String, file: String) -> ImportedFont {
        ImportedFont(postScriptName: name, familyName: name, displayName: name, fileName: file)
    }

    @Test func aCollectionsFacesGoTogether() {
        let shown = [
            Self.face("Alpha", file: "a.ttf"), Self.face("Songti-Regular", file: "s.ttc"),
            Self.face("Songti-Bold", file: "s.ttc"), Self.face("Songti-Light", file: "s.ttc"),
        ]
        let going = ReaderFontList.facesGoing(with: [shown[2]], among: shown)
        #expect(going.map(\.postScriptName) == ["Songti-Regular", "Songti-Bold", "Songti-Light"])
        #expect(ReaderFontList.removalTitle(count: going.count) == String(localized: "Delete \(3) Fonts?"))
    }

    /// A face alone in its file goes without a question.
    @Test func aSingleFaceGoesAlone() {
        let shown = [Self.face("Alpha", file: "a.ttf"), Self.face("Beta", file: "b.otf")]
        #expect(ReaderFontList.facesGoing(with: [shown[0]], among: shown) == [shown[0]])
    }
}
