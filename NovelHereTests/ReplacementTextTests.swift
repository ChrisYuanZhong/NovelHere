import AudioStore
import Foundation
import Listening
import Storage
import Testing
import TTSPlanning
@testable import NovelHere

/// The Replacements page's words (decision 121): every key it adds has its Chinese, a rule
/// is named as what it does, and a failed change is worded.
@MainActor struct ReplacementTextTests {
    private func rule(_ find: String, _ replacement: String, _ scope: ReplacementRule.Scope) -> ReplacementRule {
        ReplacementRule(pattern: find, replacement: replacement, scope: scope, bookID: "book")
    }

    /// Every key decision 121 adds is in the catalog with its zh-Hans.
    @Test func everyNewKeyHasItsChinese() throws {
        let path = try #require(Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        for (key, chinese) in Self.strings {
            #expect(bundle.localizedString(forKey: key, value: "\u{0}", table: nil) == chinese, "\(key)")
        }
    }

    /// Every title and sentence of the guide is one of those keys.
    @Test func everyGuideStringIsInTheTable() {
        for part in ReplacementGuide.parts {
            // "Advanced" was in the catalog before.
            #expect(Self.strings[part.title.key] != nil || part.id == "advanced", "\(part.id)")
            if let introduction = part.introduction { #expect(Self.strings[introduction.key] != nil, "\(part.id)") }
            for entry in part.entries {
                #expect(Self.strings[entry.title.key] != nil, "\(entry.id)")
                #expect(Self.strings[entry.text.key] != nil, "\(entry.id)")
            }
        }
    }

    @Test func aRuleIsNamedAsWhatItDoes() {
        // The test bundle's language decides the words; what is found and put there is in them.
        let replace = ReplacementText.label(rule("修练", "修炼", .displayAndTTS))
        #expect(replace.contains("修练") && replace.contains("修炼"))
        let read = ReplacementText.label(rule("单雄", "善雄", .ttsOnly))
        #expect(read.contains("单雄") && read.contains("善雄"))
        #expect(read != replace)
        let delete = ReplacementText.label(rule("（求月票）", "", .displayAndTTS))
        #expect(delete.contains("（求月票）"))
        let skip = ReplacementText.label(rule("（求月票）", "", .ttsOnly))
        #expect(skip.contains("（求月票）"))
        #expect(skip != delete)
        // A space is put there as a space, and is named: a label can't end in one.
        let space = ReplacementText.label(rule("（求月票）", " ", .displayAndTTS))
        #expect(space.contains("（求月票）"))
        #expect(space != delete)
        #expect(space == space.trimmingCharacters(in: .whitespaces))
        #expect(space != ReplacementText.label(rule("（求月票）", "x", .displayAndTTS)).replacingOccurrences(of: "x", with: " "))
    }

    @Test func aLongFindIsCutWhereItIsNamed() {
        let long = String(repeating: "很长", count: 40)
        let named = ReplacementText.named(long)
        #expect(named.count == ReplacementText.namedLength + 1)
        #expect(named.hasSuffix("…"))
        #expect(ReplacementText.named("短") == "短")
        #expect(ReplacementText.named("one\ntwo") == "one two")
    }

    /// Find is kept as typed: the spaces at its ends show.
    @Test func spacesAtTheEndsShow() {
        #expect(ReplacementText.visible(" Sponsored ") == "␣Sponsored␣")
        #expect(ReplacementText.visible("a b") == "a b")
        #expect(ReplacementText.visible("  ") == "␣␣")
        #expect(ReplacementText.visible("") == "")
        #expect(ReplacementText.visible("x  ") == "x␣␣")
    }

    @Test func everyProblemHasItsMessage() {
        let messages = [ReplacementDraft.Problem.emptyFind, .invalidRegex, .findsNoText].map(ReplacementText.message)
        #expect(Set(messages).count == 3)
        #expect(messages.allSatisfy { !$0.isEmpty })
    }

    @Test func ruleFailuresAreWorded() {
        #expect(RuleChangeFailure.invalidRule(.emptyPattern).message == ReplacementText.message(.emptyFind))
        #expect(RuleChangeFailure.invalidRule(.invalidRegex).message == ReplacementText.message(.invalidRegex))
        #expect(RuleChangeFailure.storage(.unknownBook).message == StorageError.unknownBook.message)
        #expect(!RuleChangeFailure.audioStore(.index).message.isEmpty)
    }

    /// The catalog's keys for decision 121 with their zh-Hans.
    static let strings: [String: String] = [
        "Replacements": "替换",
        "Replacement Guide": "替换指南",
        "Add Text Replacement": "添加文本替换",
        "Add Pronunciation": "添加读音替换",
        "Text Replacements": "文本替换",
        "Pronunciations": "读音替换",
        "Changes the text of the whole book, on the page and read aloud. The book's file stays as it is.": "更改整本书显示和朗读的文字，书籍文件保持不变。",
        "Changes only how the text is read aloud.": "只更改朗读时的读音。",
        "Replace %@ with %@": "将“%1$@”替换为“%2$@”",
        "Replace %@ with a space": "将“%@”替换为空格",
        "Delete %@": "删除“%@”",
        "Read %@ as %@": "将“%1$@”读作“%2$@”",
        "Don't read %@ aloud": "不朗读“%@”",
        "Deleted": "删除",
        "Not read aloud": "不朗读",
        "Regular Expression": "正则表达式",
        "Enter the text to find.": "请输入要查找的文字。",
        "This isn't a valid regular expression.": "这不是有效的正则表达式。",
        "This expression only finds empty places, not text, so it can't be used.": "此表达式只能匹配到空位置，匹配不到文字，无法使用。",
        "Kind": "类型",
        "Text Replacement": "文本替换",
        "Pronunciation": "读音替换",
        "Find": "查找",
        "Learn About Regular Expressions": "了解正则表达式",
        "Replace With": "替换为",
        "Read As": "读作",
        "Leave it empty to delete what is found. Extra spaces left behind are removed too.": "留空即删除找到的文字，删除后多余的空格也会一并去掉。",
        "Leave it empty to skip what is found when reading aloud.": "留空即在朗读时跳过找到的文字。",
        "Use $1, $2 for the parts the expression's parentheses enclose.": "可用 $1、$2 引用表达式中圆括号括起来的部分。",
        "Use This Replacement": "使用此替换",
        "New Replacement": "新建替换",
        "Edit Replacement": "编辑替换",
        "Found exactly as typed, spaces included.": "完全按输入的内容查找，包括空格。",
        "No matches in this chapter": "本章没有匹配项",
        "^[%lld match](inflect: true) in this chapter": "本章有 %lld 处匹配",
        "Counting matches…": "正在统计匹配项…",
        "The change was saved, but the stored audio couldn't be read.": "更改已保存，但无法读取已存储的音频。",
        "Try This": "试一试",
        "Left Empty": "留空",
        "Before": "替换前",
        "After": "替换后",
        "Read Aloud As": "朗读为",
        "Basics": "基础",
        "Replace Text": "替换文字",
        "A text replacement changes a word everywhere in this book, on the page and read aloud. The book's file stays as it is.": "文本替换会把整本书里的某个词换成另一个词，显示和朗读都会跟着改变，书籍文件保持不变。",
        "Fix a Pronunciation": "纠正读音",
        "A pronunciation changes only how a word is read aloud; the page stays the same. Use it for names and words the voice gets wrong.": "读音替换只改变朗读时的读音，页面上的文字不变。适合用来纠正读错的人名和多音字。",
        "Delete Text": "删除文字",
        "Leave Replace With empty to delete what is found.": "“替换为”留空，就会删除找到的文字。",
        "Rules Run in Order": "规则按顺序执行",
        "Rules run from top to bottom, and each one works on what the rules above it left, so the order can matter. Tap Edit, then drag a rule to move it.": "规则从上到下依次执行，每条规则处理的是上面的规则替换之后的文字，所以顺序可能会影响结果。轻点“编辑”，然后拖动规则即可调整顺序。",
        "Regular Expression Basics": "正则表达式基础",
        "Turn on Regular Expression to find a pattern instead of exact words. A few symbols then have a special meaning.": "想按规律查找，而不是查找固定的文字时，请打开“正则表达式”。这时有些符号会有特殊含义。",
        "Any One Character": "任意一个字符",
        "A period stands for any one character.": "英文句点代表任意一个字符。",
        "Repeats": "重复",
        "A plus sign means one or more of what comes just before it. An asterisk means none or more.": "加号表示它前面的内容出现一次或多次，星号表示出现零次或多次。",
        "A Digit": "一个数字",
        "A backslash and the letter d stand for one digit, 0 to 9.": "反斜杠加字母 d 代表一个数字（0 到 9）。",
        "One of These Characters": "其中一个字符",
        "Square brackets stand for one character out of those inside them.": "方括号代表括号里的任意一个字符。",
        "Start and End of a Line": "行首和行尾",
        "A caret stands for the start of a line and a dollar sign for its end. With both, a rule fits only a whole line. A line left empty goes away.": "脱字符 ^ 代表一行的开头，美元符号 $ 代表一行的结尾。两个都用上，规则就只匹配一整行。被清空的行会自动去掉。",
        "The Symbol Itself": "符号本身",
        "To find a symbol that has a special meaning, such as a period, an asterisk, a question mark or a bracket, put a backslash before it.": "要查找有特殊含义的符号本身（如句点、星号、问号、括号），请在它前面加一个反斜杠。",
        "Keep Part of What Was Found": "保留找到的一部分",
        "Parentheses remember the part they enclose. In Replace With, $1 puts back the first remembered part and $2 the second.": "圆括号会记住括起来的那部分。在“替换为”里，$1 代表第一对括号记住的内容，$2 代表第二对。",
        "Either One": "任选其一",
        "A vertical bar means either what is on its left or what is on its right.": "竖线表示匹配它左边或右边的内容。",
        "As Little as Possible": "尽量少匹配",
        "An asterisk takes as much as it can. With a question mark after it, it stops at the first place that fits. Without the question mark here, everything from the first opening parenthesis to the last closing one would go.": "星号会尽量多匹配。在它后面加一个问号，就会在第一个合适的位置停下。这里如果不加问号，从第一个左括号到最后一个右括号之间的内容会全部被删除。",
        "Across Several Paragraphs": "跨越多个段落",
        "A period stops at the end of a line. The brackets here stand for any character at all, a line break too, so a rule can reach across paragraphs. This one removes a block that starts with one fixed line and ends with another, whatever is between them.": "句点不会越过行尾。这里的方括号代表包括换行在内的任意字符，所以规则可以跨越多个段落。这条规则会删除以固定的一行开头、以另一行结尾的整块内容，不管中间是什么。",
        "Never Across Chapters": "不会跨章",
        "Each chapter is searched on its own. A rule never finds something that starts in one chapter and ends in the next.": "每一章都是单独查找的，规则不会匹配从一章开始、到下一章才结束的内容。",
        "Slow Expressions": "很慢的表达式",
        "Some expressions take a very long time on a long chapter. They are still applied in full, so the page and the voice wait for them, and the reader says that it is applying replacements. If the wait is too long, turn the rule off, or say more exactly what to find: fixed words at the start and the end help most.": "有些表达式在很长的章节里要运行很久。它们仍会完整生效，所以页面和朗读都会等它们运行完，阅读页会提示正在应用替换。如果等得太久，可以关闭这条规则，或者把要查找的内容写得更精确：在开头和结尾写上固定的文字最有效。",
        "Applying replacements…": "正在应用替换…",
        "This chapter's replacements are still being applied. A slow rule may be the cause, in this book or in one that is downloading. You can turn a rule off in the last tab of its book's Contents.":
            "这一章的替换还没有应用完。可能是某条规则运行很慢，它可能在这本书里，也可能在正在下载的书里。可以打开那本书的目录，在最后一个标签页里关闭这条规则。",
    ]
}
