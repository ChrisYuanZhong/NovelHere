import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import Testing
import TTSPlanning
@testable import BookLibrary

/// In-book search (PLAN 2 Reader, 10 search): what matches, the snippets, the stream chapter
/// by chapter, the cap, and stopping when the reader stops reading.
@Suite struct SearchTests {
    // MARK: - Matching

    func ranges(_ query: String, in text: String) -> [Range<Int>] {
        TextSearch(query: query)?.matches(in: Array(text.utf16)) ?? []
    }

    @Test func latinLettersAndDigitsMatchWhateverTheirCaseAndWidth() {
        let text = "abc ABC ａｂｃ ＡＢＣ Abc"
        #expect(ranges("abc", in: text) == [0..<3, 4..<7, 8..<11, 12..<15, 16..<19])
        #expect(ranges("ＡＢＣ", in: text).count == 5)
        #expect(ranges("2024", in: "２０２４年和2024年") == [0..<4, 6..<10])
        #expect(ranges("café", in: "CAFÉ和café") == [0..<4, 5..<9])
    }

    @Test func everythingElseIsAPlainSubstring() {
        #expect(ranges("母亲", in: "我看见母亲站在门口，母親没有来。") == [3..<5])
        // Full-width punctuation is not ASCII punctuation, and kana keep their width.
        #expect(ranges(",", in: "天亮了，船靠岸了,") == [8..<9])
        #expect(ranges("ｶ", in: "カｶ") == [1..<2])
    }

    @Test func matchesDoNotOverlap() {
        #expect(ranges("哈哈", in: "哈哈哈哈哈") == [0..<2, 2..<4])
    }

    @Test func aQueryIsTrimmedAndOfWhiteSpaceIsNone() {
        #expect(TextSearch(query: "  \n ") == nil)
        #expect(TextSearch(query: "") == nil)
        #expect(ranges(" 山路 ", in: "走山路。") == [1..<3])
        // Typed decomposed, found composed as the text is stored (NFC).
        #expect(ranges("cafe\u{301}", in: "café") == [0..<4])
    }

    // MARK: - Snippets

    @Test func aSnippetHasTwentyUnitsEachSideOnOneLine() {
        let before = String(repeating: "甲", count: 30)
        let after = String(repeating: "乙", count: 30)
        let text = before + "\n母亲\n" + after
        let units = Array(text.utf16)
        let match = 31..<33
        let snippet = TextSearch.snippet(of: match, in: units)
        // "…", 19 of the units before, the paragraph break as the separator (no punctuation
        // ends the paragraph), the match, the separator, 19 after, "…".
        #expect(snippet.text == "…" + String(repeating: "甲", count: 19) + " · 母亲 · " + String(repeating: "乙", count: 19) + "…")
        let matched = Array(snippet.text.utf16)[snippet.match]
        #expect(String(decoding: matched, as: UTF16.self) == "母亲")
    }

    @Test func aSnippetAtTheEdgesHasNoEllipsisAndKeepsSurrogatesWhole() {
        let short = Array("母亲来了".utf16)
        #expect(TextSearch.snippet(of: 0..<2, in: short).text == "母亲来了")
        #expect(TextSearch.snippet(of: 0..<2, in: short).match == 0..<2)
        // An emoji right where the context is cut: taken whole, not halved. An image's
        // placeholder is left out.
        let text = String(repeating: "甲", count: 5) + "😀" + String(repeating: "乙", count: 19) + "找到" + "\u{FFFC}尾"
        let units = Array(text.utf16)
        let snippet = TextSearch.snippet(of: 26..<28, in: units)
        #expect(snippet.text == "…😀" + String(repeating: "乙", count: 19) + "找到尾")
        #expect(String(decoding: Array(snippet.text.utf16)[snippet.match], as: UTF16.self) == "找到")
    }

    /// The snippet of the `index`th match of `query` in `text`, and the part of it the
    /// match range marks.
    func snippet(_ query: String, in text: String, at index: Int = 0) throws -> (text: String, marked: String) {
        let units = Array(text.utf16)
        let match = try #require(TextSearch(query: query)?.matches(in: units)[safe: index])
        let snippet = TextSearch.snippet(of: match, in: units)
        let marked = Array(snippet.text.utf16)[snippet.match]
        return (snippet.text, String(decoding: marked, as: UTF16.self))
    }

    static let hare = "The Hare, trusting to his native swiftness, cared little about the race."
    static let traveller = "The Sun suddenly shone out with all his warmth. The Traveller no sooner felt his genial rays "
        + "than he took off one garment after another."

    /// Latin text is cut at the nearer end of the word an edge falls in, never inside it
    /// ('…e Hare, trusting to his native swiftness, c…' before).
    @Test func latinSnippetsEndOnWholeWords() throws {
        let his = try snippet("his", in: Self.hare)
        #expect(his.text == "…Hare, trusting to his native swiftness,…")
        #expect(his.marked == "his")
        // 'h. The Traveller no ' + 'sooner' + ' felt his genial ray': the edge in "warmth."
        // goes in (with the period, which belongs to the text cut off); the one in "rays" out.
        #expect(try snippet("sooner", in: Self.traveller).text == "…The Traveller no sooner felt his genial rays…")
        #expect(try snippet("felt", in: Self.traveller).text == "…Traveller no sooner felt his genial rays than…")
        let genial = try snippet("GENIAL", in: Self.traveller)
        #expect(genial.text == "…no sooner felt his genial rays than he took…")
        #expect(genial.marked == "genial")
        // An apostrophe inside a word is part of it.
        let wouldnt = try snippet("cloak", in: "He said that the Traveller wouldn’t take off his cloak for anyone at all.")
        #expect(wouldnt.text == "…wouldn’t take off his cloak for anyone at all.")
    }

    /// Punctuation goes with the text it belongs to: an opening quote with the word after
    /// it, a period or a closing quote with the word before it.
    @Test func punctuationGoesWithItsText() throws {
        let text = "The Tortoise said: “Though you be swift as the wind, I will beat you in a race.” The Hare laughed."
        let wind = try snippet("as the wind", in: text)
        #expect(wind.text == "…“Though you be swift as the wind, I will beat you in…")
        #expect(wind.marked == "as the wind")
        let will = try snippet("I will", in: text)
        #expect(will.text == "…swift as the wind, I will beat you in a race.”…")
        // ASCII quotes open as well as close: kept where they are.
        let ascii = try snippet("swift as the", in: "He said: \"Though you be swift as the wind, I will win.\" Then he left.")
        #expect(ascii.text == "…said: \"Though you be swift as the wind, I will win.\"…")
        let path = try snippet("stream", in: "and bathed in a stream that lay in his path. The end of the story.")
        #expect(path.text == "and bathed in a stream that lay in his path.…")
    }

    /// A match inside a long word takes the whole word, up to `maximumContextUnits`; a word
    /// longer than that is left out rather than cut.
    @Test func aMatchInsideAWordTakesTheWholeWord() throws {
        let inside = try snippet("docious", in: "It was a supercalifragilisticexpialidocious day for everyone.")
        #expect(inside.text == "…supercalifragilisticexpialidocious day for everyone.")
        #expect(inside.marked == "docious")
        let long = String(repeating: "abcdefghij", count: 10)
        let tooLong = try snippet("efg", in: "Start \(long) end.", at: 5)
        #expect(tooLong.text == "…efg…")
        #expect(tooLong.marked == "efg")
    }

    /// A heading is a paragraph of its own: the separator stands between it and the next
    /// ('… North Wind and the Sun The North Wind and …' before).
    @Test func aParagraphBreakIsASeparatorInLatinText() throws {
        let text = "The North Wind and the Sun\nThe North Wind and the Sun disputed which was the most powerful."
        let heading = try snippet("Sun", in: text)
        #expect(heading.text == "…North Wind and the Sun · The North Wind and…")
        #expect(heading.marked == "Sun")
        let body = try snippet("Sun", in: text, at: 1)
        #expect(body.text == "…North Wind and the Sun disputed which was…")
        #expect(body.marked == "Sun")
        // After a sentence too, and once for an image's paragraph between two.
        let image = try snippet("Persuasion", in: "a stream that lay in his path.\n\u{FFFC}\nPersuasion is better than Force.")
        #expect(image.text == "…lay in his path. · Persuasion is better than Force.")
        #expect(image.marked == "Persuasion")
    }

    /// After CJK punctuation a paragraph break adds nothing ('…那里呢？ 我不知道…' and
    /// '可爱了。 这是在花园里' before); after a heading without punctuation it is the
    /// separator, also when the heading ends in a closing bracket or quote.
    @Test func aParagraphBreakAfterCJKPunctuationAddsNothing() throws {
        let where_ = try snippet(
            "我不知道", in: "他们罢：那是谁？又藏在何处呢？是他们自己逃走了罢：现在又到了那里呢？\n我不知道他们给了我多少日子；但我的手确乎是渐渐空虚了。")
        // The end goes on to the "。" two characters on ('渐渐空…' before, in 空虚).
        #expect(where_.text == "…是他们自己逃走了罢：现在又到了那里呢？我不知道他们给了我多少日子；但我的手确乎是渐渐空虚了。")
        #expect(where_.marked == "我不知道")
        let garden = try snippet("花园", in: "踏着只觉越发滑腻可爱了。\n这是在花园里。群花都还做她们的清梦。")
        #expect(garden.text == "踏着只觉越发滑腻可爱了。这是在花园里。群花都还做她们的清梦。")
        #expect(garden.marked == "花园")
        // Closing quotes after the punctuation, and "……", end the paragraph as well.
        #expect(try snippet("我", in: "他说：“走吧。”\n我没有动。").text == "他说：“走吧。”我没有动。")
        #expect(try snippet("我", in: "他说：「走吧。」\n我没有动。").text == "他说：「走吧。」我没有动。")
        #expect(try snippet("我", in: "他走了……\n我没有动。").text == "他走了……我没有动。")
        // A heading, with or without brackets or quotes around it or at its end
        // ('第一章 重生（一）他睁开眼睛' and '《背影》我与父亲' before).
        #expect(try snippet("燕子", in: "匆匆\n燕子去了，有再来的时候。").text == "匆匆 · 燕子去了，有再来的时候。")
        #expect(try snippet("我", in: "「匆匆」\n我没有动。").text == "「匆匆」 · 我没有动。")
        #expect(try snippet("他", in: "第一章 重生（一）\n他睁开眼睛，发现自己躺在一张陌生的床上。").text
            == "第一章 重生（一） · 他睁开眼睛，发现自己躺在一张陌生的床上。")
        #expect(try snippet("我", in: "《背影》\n我与父亲不相见已二年余了。").text == "《背影》 · 我与父亲不相见已二年余了。")
        #expect(try snippet("他", in: "【第一卷】\n他走进了房间。").text == "【第一卷】 · 他走进了房间。")
        // Latin punctuation, or one "…" after a Latin letter, is not CJK punctuation.
        #expect(try snippet("Then", in: "He left…\nThen she came.").text == "He left… · Then she came.")
        #expect(try snippet("我", in: "Chapter 1.\n我没有动。").text == "Chapter 1. · 我没有动。")
    }

    /// A number is a word: its "." and "," do not end it, and are no sentence's end
    /// ('…500,000 in unmarked bills' and 'about 3.…' before). So is a dotted name.
    @Test func numbersAndDottedNamesAreNotCut() throws {
        let ransom = try snippet("bills", in: "The ransom note demanded $2,500,000 in unmarked bills by Friday.")
        #expect(ransom.text == "…2,500,000 in unmarked bills by Friday.")
        #expect(ransom.marked == "bills")
        let prize = "The prize was $1,000,000,000 dollars, or about 3.14159265358979 times the cost."
        #expect(try snippet("dollars", in: prize).text == "…was $1,000,000,000 dollars, or about 3.14159265358979…")
        #expect(try snippet("times", in: prize).text == "…3.14159265358979 times the cost.")
        #expect(try snippet("train", in: "The train left at 10:30 and arrived in the city at 12:45 on the dot.").text
            == "The train left at 10:30 and…")
        let url = "Visit https://www.example.com/a/very/long/path/to/some/resource/page.html for the Sun and "
            + "https://example.org/another/really/long/path?query=value&x=1 too."
        #expect(try snippet("Sun", in: url).text == "…/page.html for the Sun and https://example.org…")
        // A number longer than the context is cut at the match, as a long word is; its "."
        // is not taken as a period.
        let pi = try snippet("2653", in: "The digits 3.14159265358979323846264338327950288419716939937510 are pi.")
        #expect(pi.text == "The digits 3.141592653…")
        #expect(pi.marked == "2653")
    }

    /// Han words and Latin words in one text both stay whole.
    @Test func mixedTextKeepsHanAndLatinWordsWhole() throws {
        let text = "昨天晚上我在图书馆里找到一本 Supercalifragilistic 的旧书，封面已经破了。"
        let book = try snippet("旧书", in: text)
        #expect(book.text == "…Supercalifragilistic 的旧书，封面已经破了。")
        #expect(book.marked == "旧书")
        // The edge after "iPa" goes out to the end of "iPad".
        let library = try snippet("图书馆", in: "我们在图书馆读了很多关于 MacBook 和 iPad 的书，读了一个下午。")
        #expect(library.text == "我们在图书馆读了很多关于 MacBook 和 iPad…")
        #expect(library.marked == "图书馆")
        // '…一起看了' and 'ChatGPT和机…' before (in 机器学习): the end goes to the text's end,
        // in reach.
        let text2 = "上个星期我们用MacBook和iPad一起看了一部关于人工智能发展历史的纪录片然后在咖啡馆里讨论了很久的ChatGPT和机器学习"
        #expect(try snippet("然后", in: text2).text == "…一起看了一部关于人工智能发展历史的纪录片然后在咖啡馆里讨论了很久的ChatGPT和机器学习")
        // '…书，用AirPods' before (in 看书): the start goes to the "，" before 用.
        #expect(try snippet("的", in: "我们用iPhone和MacBook看书，用AirPods听书，还有很多很多别的东西可以用来做这件事。").text
            == "…用AirPods听书，还有很多很多别的东西可以用来做这件事。")
    }

    static let library = "我们在图书馆读了很多关于人工智能和机器学习的书然后一起去公园散步看见了很多美丽的花朵和高大的树木还有许多可爱的小动物在草地上玩耍"

    /// Han text without punctuation in reach is cut between the words the system's
    /// segmentation finds ('…美丽的花…', '…能和机器' and '…小动…' before).
    @Test func hanSnippetsEndOnWholeWords() throws {
        // The end falls in the middle of 花朵: of two ends as near, the outer one.
        let study = try snippet("学习", in: Self.library)
        #expect(study.text == "我们在图书馆读了很多关于人工智能和机器学习的书然后一起去公园散步看见了很多美丽的花朵…")
        #expect(study.marked == "学习")
        // The start falls in 人工智能 one character from its end: the nearer end, after it;
        // the end in the middle of 动物: the outer end.
        let many = try snippet("很多", in: Self.library, at: 1)
        #expect(many.text == "…和机器学习的书然后一起去公园散步看见了很多美丽的花朵和高大的树木还有许多可爱的小动物…")
        #expect(many.marked == "很多")
    }

    /// Punctuation or white space in reach is the edge: it always ends a word, where the
    /// segmentation can err (双|眼前 to it, so '…凝然的双…' before, and still with words alone).
    @Test func hanSnippetsEndAtPunctuationInReach() throws {
        let text = "太阳他有脚啊，轻轻悄悄地挪移了；我也茫茫然跟着旋转。于是——洗手的时候，日子从水盆里过去；吃饭的时候，日子从饭碗里过去；默默时，便从凝然的双眼前过去。我觉察他去的匆匆了。"
        // '…了；我也' (in 挪移) and '日子从饭…' (in 饭碗) before.
        #expect(try snippet("时候", in: text).text == "…我也茫茫然跟着旋转。于是——洗手的时候，日子从水盆里过去；吃饭的时候，日子从饭碗里过去；…")
        let dinner = try snippet("时候", in: text, at: 1)
        #expect(dinner.text == "…——洗手的时候，日子从水盆里过去；吃饭的时候，日子从饭碗里过去；默默时，便从凝然的双眼前过去。…")
        #expect(dinner.marked == "时候")
        // A space ends a word as well ('…ารเว้นวรรค' before, in การ).
        #expect(try snippet("ภาษา", in: "ภาษาไทยเป็นภาษาที่ไม่มีการเว้นวรรคระหว่างคำ ภาษาไทยมีวรรณยุกต์", at: 2).text
            == "…การเว้นวรรคระหว่างคำ ภาษาไทยมีวรรณยุกต์")
    }

    /// The "." of "3.14", the ":" of "10:30" and the apostrophe of "don't" are inside a
    /// word, so an edge in Han text near one does not end at it ('…30才终于看见',
    /// '…约3.…' and '…14米' before).
    @Test func punctuationInsideANumberOrWordIsNoBreakInHanText() throws {
        let time = "那天晚上10:30才终于看见他从远处慢慢地向我们这边走过来的时候，大家都松了一口气。"
        #expect(try snippet("时候", in: time).text == "…终于看见他从远处慢慢地向我们这边走过来的时候，大家都松了一口气。")
        let after = try snippet("时候", in: "时候" + String(repeating: "甲", count: 13) + "约3.14米" + String(repeating: "乙", count: 28))
        #expect(after.text.contains("3.14"))
        #expect(!after.text.contains("3.…"))
        let before = try snippet("时候", in: String(repeating: "乙", count: 30) + "约3.14米" + String(repeating: "甲", count: 14) + "时候")
        #expect(!before.text.hasPrefix("…14"))
        #expect(!before.text.hasPrefix("…."))
        let word = try snippet("时候", in: "时候" + String(repeating: "甲", count: 13) + "don't" + String(repeating: "乙", count: 28))
        #expect(!word.text.contains("don…"))
        #expect(!word.text.contains("don'…"))
    }

    /// Kana, traditional Han, Thai, Lao, Khmer and Myanmar keep their words whole too (each
    /// was cut inside a word before: テキスト, インターナショナル, 群花, การ, ການ, មាន, ကြား).
    @Test func otherScriptsWithoutSpacesEndOnWholeWords() throws {
        #expect(try snippet("時", in: "日本語のテキストでは、単語の間にスペースがありません。時々カタカナも使います。").text
            == "…単語の間にスペースがありません。時々カタカナも使います。")
        let friend = try snippet("友達", in: "インターナショナルコミュニケーションセンターで働いている友達は毎朝早く起きて電車に乗って会社へ行きます")
        #expect(friend.text == "…コミュニケーションセンターで働いている友達は毎朝早く起きて電車に乗って会社へ行きます")
        #expect(friend.marked == "友達")
        let traditional = "這是在花園裡。群花都還做她們的清夢。那微雨偷偷洗去她們的塵垢，她們的甜軟的光澤便自煥發了。"
        #expect(try snippet("塵垢", in: traditional).text == "…群花都還做她們的清夢。那微雨偷偷洗去她們的塵垢，她們的甜軟的光澤便自煥發了。")
        let thai = try snippet("ภาษา", in: "ภาษาไทยเป็นภาษาที่ไม่มีการเว้นวรรคระหว่างคำ ภาษาไทยมีวรรณยุกต์")
        #expect(thai.text == "ภาษาไทยเป็นภาษาที่ไม่มี…")
        #expect(thai.marked == "ภาษา")
        #expect(try snippet("ພາສາ", in: "ພາສາລາວເປັນພາສາທີ່ບໍ່ມີການຍະຫວ່າງລະຫວ່າງຄໍາ").text == "ພາສາລາວເປັນພາສາທີ່ບໍ່ມີ…")
        #expect(try snippet("ភាសា", in: "ភាសាខ្មែរគឺជាភាសាដែលមិនមានដកឃ្លារវាងពាក្យ").text == "ភាសាខ្មែរគឺជាភាសាដែលមិន…")
        #expect(try snippet("ဘာသာ", in: "မြန်မာဘာသာစကားသည်စကားလုံးများကြားတွင်နေရာလွတ်မရှိပါ").text
            == "မြန်မာဘာသာစကားသည်စကားလုံးများ…")
    }

    /// The segmentation (the root locale) keeps the words of simplified and traditional
    /// Chinese and of Japanese whole, each in its own text, and gives offsets in the whole
    /// text when it segments a part of it.
    @Test func theSegmentationKeepsEveryHanLanguagesWordsWhole() throws {
        let words = WordSegmenter()
        for (text, word) in [("我们的日子为什么一去不复返呢", "为什么"), ("這是在花園裡。", "花園"), ("日本語のテキストでは、単語の間に", "単語")] {
            let units = Array(text.utf16)
            let start = try #require(text.range(of: word)).lowerBound.utf16Offset(in: text)
            let breaks = words.boundaries(of: 0..<units.count, in: units)
            #expect(breaks.contains(start) && breaks.contains(start + word.utf16.count), "\(word)")
            #expect(!(start + 1..<start + word.utf16.count).contains { breaks.contains($0) }, "\(word)")
        }
        // A part: "子为什么一" of the first text, offsets from the text's start.
        let units = Array("我们的日子为什么一去不复返呢".utf16)
        #expect(words.boundaries(of: 4..<9, in: units).sorted() == [4, 5, 8, 9])
    }

    /// A snippet segments a few dozen units around each edge, however long the chapter, and
    /// nothing in a script written with spaces.
    @Test func aSnippetSegmentsOnlyAroundItsEdges() throws {
        let units = Array(String(repeating: Self.library, count: 16_000).utf16)
        #expect(units.count > 1_000_000)
        let search = try #require(TextSearch(query: "散步"))
        let match = try #require(search.matches(in: units).first { $0.lowerBound > units.count / 2 })
        let words = WordSegmenter()
        let range = TextSearch.snippetRange(of: match, in: units, words: words)
        #expect(words.segmentedUnits > 0)
        // Each edge: the window's side (`contextUnits + maximumContextUnits`) and
        // `contextUnits` into the match or past it.
        #expect(words.segmentedUnits <= 2 * (2 * TextSearch.contextUnits + TextSearch.maximumContextUnits))
        #expect(match.lowerBound - range.lowerBound <= TextSearch.maximumContextUnits)
        #expect(range.upperBound - match.upperBound <= TextSearch.maximumContextUnits)
        let latin = WordSegmenter()
        let units2 = Array(Self.traveller.utf16)
        _ = TextSearch.snippet(of: try #require(TextSearch(query: "genial")?.matches(in: units2).first), in: units2, words: latin)
        #expect(latin.segmentedUnits == 0)
    }

    /// Emoji and other clusters are never split, at an edge or by the match range.
    @Test func emojiStayWhole() throws {
        let family = "👨‍👩‍👧‍👦"
        let text = "我们一家人" + family + "一起去公园散步，看见了很多花。"
        // The text's start is in reach ('…们一家人' before, in 我们).
        let walk = try snippet("散步", in: text)
        #expect(walk.text == "我们一家人" + family + "一起去公园散步，看见了很多花。")
        let cut = String(repeating: "甲", count: 15) + family + String(repeating: "乙", count: 12) + "散步" + String(repeating: "丙", count: 30)
        let edge = try snippet("散步", in: cut)
        #expect(edge.text == "…" + family + String(repeating: "乙", count: 12) + "散步" + String(repeating: "丙", count: 20) + "…")
        #expect(edge.marked == "散步")
        // A match ending inside a cluster: the range marks what matched; the row widens it.
        let heart = try snippet("❤", in: "我\u{2764}\u{FE0F}你")
        #expect(heart.text == "我\u{2764}\u{FE0F}你")
        #expect(heart.marked == "\u{2764}")
        let thumbs = try snippet("good", in: "This is good👍🏽 news for everyone who reads the paper.")
        #expect(thumbs.text == "This is good👍🏽 news for everyone…")
        // Flags pair from the start of their run: a window that starts between the two
        // indicators of one still shows whole, right flags ('…🇪🇯🇵🇨🇳…' before).
        let codes = ["US", "GB", "FR", "DE", "JP", "CN", "KR", "IT", "ES", "CA", "AU", "BR", "IN", "MX", "NL", "SE", "CH", "NO"]
        let flags = codes.map { code in
            String(String.UnicodeScalarView(code.unicodeScalars.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 0x41) }))
        }
        for text in [flags.joined() + " a flags here", "x" + flags.joined() + " a flags here"] {
            let run = try snippet("flags", in: text)
            #expect(run.text == "…" + flags[13...].joined() + " a flags here")
            #expect(run.marked == "flags")
        }
    }

    @Test func matchesAtTheStartOrEndOfAChapterHaveNoEllipsisThere() throws {
        let start = try snippet("The", in: Self.hare)
        #expect(start.text == "The Hare, trusting to…")
        #expect(start.marked == "The")
        let end = try snippet("race", in: Self.hare)
        #expect(end.text == "…little about the race.")
        #expect(end.marked == "race")
        // An image before the first paragraph is not text cut off.
        #expect(try snippet("Hare", in: "\u{FFFC}\nThe Hare and the Tortoise").text == "The Hare and the Tortoise")
        let chinese = try snippet("燕子", in: "燕子去了，有再来的时候；杨柳枯了，有再青的时候；桃花谢了，有再开的时候。")
        // '…的时…' and '…柳枯了' before, in 时候 and 杨柳.
        #expect(chinese.text == "燕子去了，有再来的时候；杨柳枯了，有再青的时候；…")
        let chineseEnd = try snippet("时候。", in: "燕子去了，有再来的时候；杨柳枯了，有再青的时候；桃花谢了，有再开的时候。")
        #expect(chineseEnd.text == "…杨柳枯了，有再青的时候；桃花谢了，有再开的时候。")
        #expect(chineseEnd.marked == "时候。")
    }

    // MARK: - Through the library

    @Test func aBookIsSearchedChapterByChapter() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "山路.txt"))
        var hits: [SearchHit] = []
        for try await hit in fixture.library.search(bookID: book.id, query: "母亲") { hits.append(hit) }
        #expect(hits.map(\.chapterIndex) == hits.map(\.chapterIndex).sorted())
        #expect(hits.count == 2)
        for hit in hits {
            let text = try await fixture.library.displayChapter(bookID: book.id, index: hit.chapterIndex).text
            let found = Array(text.utf16)[hit.utf16Range]
            #expect(String(decoding: found, as: UTF16.self) == "母亲")
            #expect(hit.position == TextPosition(chapterIndex: hit.chapterIndex, utf16Offset: hit.utf16Range.lowerBound))
            #expect(hit.snippet.contains("母亲"))
            #expect(!hit.snippet.contains("\n"))
            #expect(hit.chapterTitle == (try await fixture.library.outline(bookID: book.id)).chapters[hit.chapterIndex].title)
        }
        var none: [SearchHit] = []
        for try await hit in fixture.library.search(bookID: book.id, query: "没有这句话") { none.append(hit) }
        #expect(none.isEmpty)
    }

    /// Decision 121: the search goes through the text the reader shows, and its hits point
    /// into that text.
    @Test func searchFindsReplacedTextAtShownOffsets() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "山路.txt"))
        fixture.rules.set([
            ReplacementRule(pattern: "我", replacement: "在下", scope: .displayAndTTS, bookID: book.id),
            ReplacementRule(pattern: "母亲", replacement: "老夫人", scope: .displayAndTTS, bookID: book.id),
            // A pronunciation is not text: it is not found.
            ReplacementRule(pattern: "老夫人", replacement: "太夫人", bookID: book.id),
        ])
        func hits(_ query: String) async throws -> [SearchHit] {
            var hits: [SearchHit] = []
            for try await hit in fixture.library.search(bookID: book.id, query: query) { hits.append(hit) }
            return hits
        }
        let found = try await hits("老夫人")
        #expect(found.map(\.chapterIndex) == [1, 2])
        for hit in found {
            let shown = try await fixture.library.shownChapter(bookID: book.id, index: hit.chapterIndex)
            let units = Array(shown.content.text.utf16)
            #expect(String(decoding: units[hit.utf16Range], as: UTF16.self) == "老夫人")
            #expect(hit.snippet == TextSearch.snippet(of: hit.utf16Range, in: units).text)
            // Where the reader would persist it: the replaced word in the stored text, which
            // the rule before moved away from the shown offset.
            let stored = Array(try await fixture.library.storedContent(bookID: book.id, index: hit.chapterIndex).text.utf16)
            let storedRange = shown.offsets.stored(fromShown: hit.utf16Range)
            #expect(String(decoding: stored[storedRange], as: UTF16.self) == "母亲")
            #expect(hit.chapterIndex == 2 || storedRange != hit.utf16Range)
        }
        // What the rules replaced is not in the book any more, and what is only spoken never was.
        #expect(try await hits("母亲").isEmpty)
        #expect(try await hits("太夫人").isEmpty)
        #expect(try await hits("看见老夫人站在门口等在下").count == 1)
    }

    /// A search replaces every chapter of the book; none of them is kept, and the chapters
    /// the reader holds stay.
    @Test func aSearchDoesNotKeepTheChaptersItReplaces() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "山路.txt"))
        fixture.rules.set([ReplacementRule(pattern: "母亲", replacement: "老夫人", scope: .displayAndTTS, bookID: book.id)])
        let gate = ReplacementGate()
        await fixture.library.holdReplacements(gate.hold)
        gate.open()
        func search() async throws -> Int {
            var count = 0
            for try await _ in fixture.library.search(bookID: book.id, query: "老夫人") { count += 1 }
            return count
        }
        #expect(try await search() == 2)
        #expect(gate.replacements == book.chapterCount)
        #expect(await fixture.library.shownChapters.count == 0)

        let read = try await fixture.library.shownChapter(bookID: book.id, index: 2)
        let kept = await fixture.library.shownChapters
        #expect(kept.keys == [ChapterKey(bookID: book.id, chapterIndex: 2)])
        #expect(try await search() == 2)
        // The kept chapter served the search; the others were made again and dropped.
        #expect(gate.replacements == 2 * book.chapterCount)
        #expect(await fixture.library.shownChapters.keys == kept.keys)
        #expect(await fixture.library.shownChapters.totalCost == kept.totalCost)
        #expect(try await fixture.library.shownChapter(bookID: book.id, index: 2) == read)
    }

    /// The sample book's hits for the App Store screenshots' queries show whole words at
    /// both edges ('…子去了', '…柳枯了', '为什…', '…移了', '日子从饭…' and '凝然的双…' before):
    /// every edge between two Han characters is a word boundary of the whole chapter's
    /// segmentation, and the snippet the search delivers is the one `snippetRange` measures.
    @Test func theSampleBooksHitsShowWholeWords() async throws {
        let fixture = try LibraryFixture()
        let url = try #require(Bundle.module.url(forResource: "ZhuZiqingEssays", withExtension: "epub", subdirectory: "Fixtures"))
        let book = try await fixture.importNew(url)
        var snippets: [String] = []
        for query in ["时候", "日子"] {
            var hits: [SearchHit] = []
            for try await hit in fixture.library.search(bookID: book.id, query: query) { hits.append(hit) }
            #expect(hits.count > 5)
            for hit in hits {
                let units = Array(try await fixture.library.displayChapter(bookID: book.id, index: hit.chapterIndex).text.utf16)
                #expect(hit.snippet == TextSearch.snippet(of: hit.utf16Range, in: units).text)
                let breaks = WordSegmenter().boundaries(of: 0..<units.count, in: units)
                let range = TextSearch.snippetRange(of: hit.utf16Range, in: units)
                for edge in [range.lowerBound, range.upperBound] where edge > 0 && edge < units.count {
                    let around = [units[edge - 1], units[edge]].compactMap { Unicode.Scalar($0) }
                    if around.count == 2, around.allSatisfy(\.properties.isIdeographic) {
                        #expect(breaks.contains(edge), "\(hit.snippet)")
                    }
                }
                snippets.append(hit.snippet)
            }
        }
        for cut in ["…子去了", "…柳枯了", "为什…", "…移了", "日子从饭…", "凝然的双…"] {
            #expect(!snippets.contains { $0.contains(cut) }, "\(cut)")
        }
        for expected in [
            "…燕子去了，有再来的时候；杨柳枯了，有再青的时候；桃花谢了，有再开的时候。但是，聪明的，…",
            "…杨柳枯了，有再青的时候；桃花谢了，有再开的时候。但是，聪明的，你告诉我，我们的日子为什么…",
            "…我也茫茫然跟着旋转。于是——洗手的时候，日子从水盆里过去；吃饭的时候，日子从饭碗里过去；…",
            "…——洗手的时候，日子从水盆里过去；吃饭的时候，日子从饭碗里过去；默默时，便从凝然的双眼前过去。…",
        ] {
            #expect(snippets.contains(expected), "\(expected)")
        }
    }

    @Test func aBookThatIsNotThereEndsTheSearch() async throws {
        let fixture = try LibraryFixture()
        await #expect(throws: BookSearchError.text(.unknownBook)) {
            for try await _ in fixture.library.search(bookID: "nobody", query: "母亲") {}
        }
    }

    @Test func theHitsStopAtTheLimitAndSaySo() async throws {
        let chapters = [String(repeating: "啊", count: 700), String(repeating: "啊", count: 700), "啊"]
        let stream = BookLibrary.searchStream(
            query: "啊", outline: { () async throws(BookTextError) in Self.outline(chapters) },
            chapter: { (index: Int) async throws(BookTextError) in ShownChapter(stored: ChapterContent(title: "", text: chapters[index])) })
        var hits: [SearchHit] = []
        await #expect(throws: BookSearchError.hitLimitReached(limit: 1_000)) {
            for try await hit in stream { hits.append(hit) }
        }
        #expect(hits.count == BookLibrary.searchHitLimit)
        #expect(hits.last?.chapterIndex == 1)
    }

    /// The reader stops reading after the first hit: the chapter being read is the last one.
    @Test func cancelingStopsTheSearchBeforeTheNextChapter() async throws {
        let chapters = (0..<10).map { "第\($0)章：母亲在门口。" }
        let reads = Mutex<[Int]>([])
        let gate = AsyncGate()
        let stream = BookLibrary.searchStream(
            query: "母亲", outline: { () async throws(BookTextError) in Self.outline(chapters) },
            chapter: { (index: Int) async throws(BookTextError) in
                reads.withLock { $0.append(index) }
                if index == 1 { await gate.wait() }
                return ShownChapter(stored: ChapterContent(title: "", text: chapters[index]))
            })
        let firstHit = Mutex<SearchHit?>(nil)
        let consumer = Task {
            for try await hit in stream {
                firstHit.withLock { $0 = hit }
            }
        }
        while reads.withLock({ $0 }) != [0, 1] || firstHit.withLock({ $0 }) == nil { await Task.yield() }
        consumer.cancel()
        _ = await consumer.result
        await gate.open()
        // Give a search that went on the chance to read on.
        for _ in 0..<1_000 { await Task.yield() }
        #expect(reads.withLock { $0 } == [0, 1])
        #expect(firstHit.withLock { $0 }?.chapterIndex == 0)
    }

    /// PLAN 2 asks for search in a reader of long books: the test book (2.84M characters)
    /// searched whole. Skipped without it; prints the time.
    @Test(.enabled(if: LocalTestBook.isAvailable))
    func theTestBookIsSearchedWhole() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(LocalTestBook.url)
        let clock = ContinuousClock()
        for query in ["的", "天才", "Z"] {
            let start = clock.now
            var count = 0
            var capped = false
            do {
                for try await _ in fixture.library.search(bookID: book.id, query: query) { count += 1 }
            } catch BookSearchError.hitLimitReached {
                capped = true
            }
            let elapsed = clock.now - start
            print("search '\(query)': \(count) hits\(capped ? " (capped)" : ""), \(elapsed.formatted(.units(allowed: [.milliseconds])))")
            #expect(elapsed < .seconds(30))
        }
    }

    static func outline(_ chapters: [String]) -> BookOutline {
        BookOutline(
            bookID: "book", metadata: BookMetadata(title: "书"), format: .txt, toc: [],
            chapters: chapters.indices.map {
                ChapterOutline(index: $0, title: "第\($0)章", utf16Length: chapters[$0].utf16.count, textHash: "\($0)", isFrontMatter: false)
            })
    }
}

/// A door a task waits at until the test opens it.
actor AsyncGate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
