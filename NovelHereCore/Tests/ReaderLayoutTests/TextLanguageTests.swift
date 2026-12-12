import CoreModel
import CoreText
import Foundation
import Testing
import TXTImport
@testable import ReaderLayout

/// The language a chapter is set for (`TextLanguage`): a TXT book declares none, nor does an
/// EPUB without `dc:language`, and some EPUBs write Chinese as "chi" or "cn"; a Chinese
/// chapter is still set in PingFang, whose “ ” and …… are Chinese forms.
struct TextLanguageTests {
    static let simplified = Fixture.passages[0...3].joined(separator: "\n")
    /// The same sort of text in traditional characters (written for this test).
    static let traditional = "我們這裡的學生說，時間過得很快，還沒來得及問他為什麼，他已經開門走了。"

    static func fontName(declared: String?, text: String) -> String {
        let content = ChapterContent(title: "", text: text)
        let chapter = ChapterText(content: content, appearance: ReaderAppearance(), palette: Fixture.palette, language: declared)
        return chapter.style.fontName
    }

    @Test func aChapterWithoutALanguageIsSetByItsCharacters() {
        #expect(TextLanguage.resolved(declared: nil, text: Self.simplified) == "zh-Hans")
        #expect(TextLanguage.resolved(declared: nil, text: Self.traditional) == "zh-Hant")
        #expect(Self.fontName(declared: nil, text: Self.simplified) == "PingFangSC-Regular")
        #expect(Self.fontName(declared: nil, text: Self.traditional) == "PingFangTC-Regular")
        #expect(Self.fontName(declared: "", text: Self.simplified) == "PingFangSC-Regular")
        // Latin text, Japanese and Korean keep the system's font.
        #expect(TextLanguage.resolved(declared: nil, text: "It was a bright cold day in April.") == nil)
        #expect(TextLanguage.resolved(declared: nil, text: "吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。") == nil)
        #expect(TextLanguage.resolved(declared: nil, text: "나는 고양이로소이다. 이름은 아직 없다.") == nil)
        #expect(!Self.fontName(declared: nil, text: "It was a bright cold day in April.").hasPrefix("PingFang"))
    }

    @Test func oldWaysOfWritingChineseAreChinese() {
        #expect(Self.fontName(declared: "chi", text: Self.simplified) == "PingFangSC-Regular")
        #expect(Self.fontName(declared: "zho", text: Self.traditional) == "PingFangTC-Regular")
        #expect(Self.fontName(declared: "cn", text: Self.simplified) == "PingFangSC-Regular")
        #expect(Self.fontName(declared: "CN", text: Self.simplified) == "PingFangSC-Regular")
        // A bare "zh" leaves the script to the text; a tag that names it is kept.
        #expect(Self.fontName(declared: "zh", text: Self.traditional) == "PingFangTC-Regular")
        #expect(Self.fontName(declared: "zh-CN", text: Self.traditional) == "PingFangSC-Regular")
        #expect(Self.fontName(declared: "zh-TW", text: Self.simplified) == "PingFangTC-Regular")
        // Another declared language is kept, whatever the text; nonsense is not.
        #expect(TextLanguage.resolved(declared: "en", text: Self.simplified) == "en")
        #expect(TextLanguage.resolved(declared: "und", text: Self.simplified) == "zh-Hans")
        #expect(TextLanguage.resolved(declared: "xq", text: Self.simplified) == "zh-Hans")
    }

    /// Every Chinese language written in Han characters is set in PingFang: Cantonese,
    /// Classical Chinese, Wu, Min Nan, Hakka ... A bare tag leaves the script to the text, as
    /// "zh" does, and to the language's usual one when the text says nothing.
    @Test func everyHanScriptChineseLanguageIsChinese() {
        for tag in ["yue", "lzh", "wuu", "nan", "hak", "cmn", "gan", "hsn", "cjy", "cdo"] {
            #expect(Self.fontName(declared: tag, text: Self.simplified) == "PingFangSC-Regular", "\(tag)")
            #expect(Self.fontName(declared: tag, text: Self.traditional) == "PingFangTC-Regular", "\(tag)")
        }
        #expect(TextLanguage.resolved(declared: "yue", text: Self.traditional) == "yue-Hant")
        #expect(TextLanguage.resolved(declared: "yue", text: "") == "yue")
        #expect(TextStyle.chineseFaceName(for: "yue") == "PingFangTC-Regular")
        #expect(TextStyle.chineseFaceName(for: "wuu") == "PingFangSC-Regular")
        #expect(TextStyle.chineseFaceName(for: "yue-Hans-CN") == "PingFangSC-Regular")
        #expect(TextStyle.chineseFaceName(for: "lzh-Hant") == "PingFangTC-Regular")
        // Min Nan in Latin letters (Pe̍h-ōe-jī), Japanese and Korean are not.
        #expect(TextStyle.chineseFaceName(for: "nan-Latn") == nil)
        #expect(TextStyle.chineseFaceName(for: "ja") == nil)
        #expect(TextStyle.chineseFaceName(for: "ko") == nil)
    }

    /// The text carries the language for CoreText's line breaking and glyph forms, and the
    /// layout depends on it.
    @Test func theChaptersLanguageIsInItsTextAndLayout() {
        let content = ChapterContent(title: "", text: Self.simplified)
        let chapter = ChapterText(content: content, appearance: ReaderAppearance(), palette: Fixture.palette)
        #expect(chapter.language == "zh-Hans")
        #expect(chapter.string.attribute(.coreTextLanguage, at: 0, effectiveRange: nil) as? String == "zh-Hans")
        #expect(chapter.layoutKey.language == "zh-Hans")
    }

    /// A TXT book in GB18030, the usual format of Chinese web novels, is set in PingFang.
    @Test func aGB18030BookIsSetInPingFang() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("故乡.txt")
        let gb18030 = TextEncodings.gb18030
        try #require(("第一章 故乡\n" + Self.simplified).data(using: gb18030)).write(to: file)
        let book = try TXTBook(url: file)
        #expect(book.encoding == gb18030)
        #expect(book.metadata.language == nil)
        let chapter = try book.chapter(at: book.chapterCount - 1)
        let text = ChapterText(
            content: chapter, appearance: ReaderAppearance(), palette: Fixture.palette, language: book.metadata.language)
        #expect(text.style.fontName == "PingFangSC-Regular")
    }

    /// Bold Text sets the body one weight heavier; the layout follows.
    @Test func boldTextSetsTheBodyHeavier() {
        let regular = Fixture.text(language: "zh-CN")
        let bold = Fixture.text(language: "zh-CN", boldText: true)
        #expect(regular.style.fontName == "PingFangSC-Regular")
        #expect(bold.style.fontName == "PingFangSC-Medium")
        #expect(bold.layoutKey != regular.layoutKey)
        let latin = Fixture.text(ChapterContent(title: "", text: "Plain text."), boldText: true)
        let weight = (CTFontCopyTraits(latin.style.body) as? [CFString: Any])?[kCTFontWeightTrait] as? NSNumber
        #expect((weight?.doubleValue ?? 0) > 0.1)
        // A font with nothing heavier stays as it is.
        let heaviest = CTFontCreateWithName("PingFangSC-Semibold" as CFString, 19, nil)
        #expect(CTFontCopyPostScriptName(TextStyle.oneWeightHeavier(heaviest)) as String == "PingFangSC-Semibold")
    }

    /// Strong (and the book's bold) on Bold Text's heavier body is heavier still, slanted or
    /// not, in the body's family. CoreText answers bold for the system font's medium with the
    /// medium itself.
    @Test func boldIsHeavierThanBoldTextsBody() {
        func weight(_ font: CTFont) -> Double {
            ((CTFontCopyTraits(font) as? [CFString: Any])?[kCTFontWeightTrait] as? NSNumber)?.doubleValue ?? 0
        }
        func isItalic(_ font: CTFont) -> Bool { CTFontGetSymbolicTraits(font).contains(.traitItalic) }
        for language in [nil, "en", "zh-CN"] as [String?] {
            let body = Fixture.text(language: language, boldText: true).style.body
            for base in [body, TextStyle.adding(.traitItalic, to: body)] {
                let bold = TextStyle.adding(.traitBold, to: base)
                let names = "\(CTFontCopyPostScriptName(bold)) on \(CTFontCopyPostScriptName(base))"
                #expect(weight(bold) > weight(base), "\(names)")
                #expect(isItalic(bold) == isItalic(base), "\(names)")
                #expect(CTFontCopyFamilyName(bold) as String == CTFontCopyFamilyName(base) as String, "\(names)")
                #expect(CTFontGetSize(bold) == CTFontGetSize(base), "\(names)")
            }
        }
        // A face with nothing heavier stays as it is.
        let heaviest = CTFontCreateWithName("PingFangSC-Semibold" as CFString, 19, nil)
        #expect(CTFontCopyPostScriptName(TextStyle.adding(.traitBold, to: heaviest)) as String == "PingFangSC-Semibold")
    }
}
