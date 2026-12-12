import Foundation
import TTSPlanning

/// What the replacement guide says (decision 121): for readers who have never written a
/// regular expression, the basics first (what the two kinds of rule do, deleting, the order,
/// then the few symbols that cover most needs), and after them the advanced ones. Each entry
/// is a plain sentence and, where one helps, a small example in a novel's manner: what to
/// type, a line before and the line after. Try This puts the example into the editor.
///
/// The examples are data, not strings of the catalog: one in English and one in Chinese,
/// each made of that language's own text (a novel's wording, its punctuation), chosen by the
/// app's language. `ReplacementGuideTests` runs every one of them through the library's own
/// replacer, so the guide never shows an "after" the app would not produce.
///
/// Two rules for every example, since Try This and the checkmark save it for the whole book
/// as it stands:
/// - It is something a reader would want, and it is safe to save: what it finds is tied to
///   fixed words (`Page \d+`, never a bare `\d+`; `\(T/N:.*?\)`, never every parenthesis),
///   so it changes only the kind of text its passage shows.
/// - Every passage is made up for the guide. None is taken from a book, and none names a
///   person, a character of a novel, a translator, a site or a product: people are a surname
///   with a title (Old Zhou, 单掌柜) and the rest are the genre's common words.
enum ReplacementGuide {
    /// What an example types and what it does to one passage.
    struct Sample: Equatable {
        let find: String
        /// Empty deletes what is found.
        let replacement: String
        /// A passage as the book has it; "\n" separates paragraphs.
        let before: String
        /// The passage with the rule applied: as shown for a text replacement, as read aloud
        /// for a pronunciation.
        let after: String
    }

    struct Example: Equatable {
        let kind: ReplacementDraft.Kind
        let isRegex: Bool
        let english: Sample
        let chinese: Sample

        func sample(appLanguage: String) -> Sample {
            ReplacementGuide.usesChinese(appLanguage: appLanguage) ? chinese : english
        }

        /// The example as the editor's draft: what Try This fills in.
        func draft(appLanguage: String) -> ReplacementDraft {
            let sample = sample(appLanguage: appLanguage)
            return ReplacementDraft(kind: kind, find: sample.find, replacement: sample.replacement, isRegex: isRegex)
        }
    }

    struct Entry: Identifiable, Equatable {
        /// Names the entry in tests and accessibility identifiers.
        let id: String
        /// The symbols the entry is about, shown beside its title; nil for one about no symbol.
        let symbols: String?
        let title: LocalizedStringResource
        let text: LocalizedStringResource
        let example: Example?

        static func == (lhs: Entry, rhs: Entry) -> Bool { lhs.id == rhs.id }
    }

    struct Part: Identifiable, Equatable {
        let id: String
        let title: LocalizedStringResource
        /// A line under the title, before the entries.
        let introduction: LocalizedStringResource?
        let entries: [Entry]

        static func == (lhs: Part, rhs: Part) -> Bool { lhs.id == rhs.id }
    }

    /// Chinese examples for a Chinese app, English ones otherwise.
    static func usesChinese(appLanguage: String) -> Bool {
        appLanguage.hasPrefix("zh")
    }

    /// The app's language, as the bundle runs in it.
    static var appLanguage: String { Bundle.main.preferredLocalizations.first ?? "en" }

    static let parts: [Part] = [basics, expressionBasics, advanced]

    // MARK: - Basics

    static let basics = Part(
        id: "basics",
        title: LocalizedStringResource("Basics", comment: "Replacement guide: the first part's title."),
        introduction: nil,
        entries: [
            Entry(
                id: "text", symbols: nil,
                title: LocalizedStringResource("Replace Text", comment: "Replacement guide: an entry's title."),
                text: LocalizedStringResource("A text replacement changes a word everywhere in this book, on the page and read aloud. The book's file stays as it is.", comment: "Replacement guide: what a text replacement does."),
                example: Example(
                    kind: .text, isRegex: false,
                    english: Sample(
                        find: "cultivater", replacement: "cultivator",
                        before: "A young cultivater entered the hall.", after: "A young cultivator entered the hall."),
                    chinese: Sample(find: "修练", replacement: "修炼", before: "他在山洞里修练了三年。", after: "他在山洞里修炼了三年。"))),
            Entry(
                id: "pronunciation", symbols: nil,
                title: LocalizedStringResource("Fix a Pronunciation", comment: "Replacement guide: an entry's title."),
                text: LocalizedStringResource("A pronunciation changes only how a word is read aloud; the page stays the same. Use it for names and words the voice gets wrong.", comment: "Replacement guide: what a pronunciation is for."),
                example: Example(
                    kind: .pronunciation, isRegex: false,
                    english: Sample(
                        find: "Zhou", replacement: "Joe", before: "Old Zhou smiled.", after: "Old Joe smiled."),
                    chinese: Sample(find: "单掌柜", replacement: "善掌柜", before: "单掌柜走进了大厅。", after: "善掌柜走进了大厅。"))),
            Entry(
                id: "delete", symbols: nil,
                title: LocalizedStringResource("Delete Text", comment: "Replacement guide: an entry's title."),
                text: LocalizedStringResource("Leave Replace With empty to delete what is found.", comment: "Replacement guide: an empty Replace With deletes."),
                example: Example(
                    kind: .text, isRegex: false,
                    english: Sample(
                        find: "[T/N: lol]", replacement: "", before: "The elder nodded.[T/N: lol]",
                        after: "The elder nodded."),
                    chinese: Sample(find: "（本章未完，请翻页）", replacement: "", before: "他推开了门。（本章未完，请翻页）", after: "他推开了门。"))),
            Entry(
                id: "order", symbols: nil,
                title: LocalizedStringResource("Rules Run in Order", comment: "Replacement guide: an entry's title."),
                text: LocalizedStringResource("Rules run from top to bottom, and each one works on what the rules above it left, so the order can matter. Tap Edit, then drag a rule to move it.", comment: "Replacement guide: the rules' order and how to change it."),
                example: nil),
        ])

    // MARK: - Regular expression basics

    static let expressionBasics = Part(
        id: "expressionBasics",
        title: LocalizedStringResource("Regular Expression Basics", comment: "Replacement guide: the second part's title."),
        introduction: LocalizedStringResource("Turn on Regular Expression to find a pattern instead of exact words. A few symbols then have a special meaning.", comment: "Replacement guide: what the Regular Expression switch is for."),
        entries: [
            Entry(
                id: "anyCharacter", symbols: ".",
                title: LocalizedStringResource("Any One Character", comment: "Replacement guide: the entry about the . symbol."),
                text: LocalizedStringResource("A period stands for any one character.", comment: "Replacement guide: what . means in a regular expression."),
                example: Example(
                    kind: .text, isRegex: true,
                    english: Sample(
                        find: "m.gic", replacement: "magic", before: "The m*gic circle glowed.", after: "The magic circle glowed."),
                    chinese: Sample(find: "魔.法", replacement: "魔法", before: "地上的魔*法阵亮了起来。", after: "地上的魔法阵亮了起来。"))),
            Entry(
                id: "repeats", symbols: "+  *",
                title: LocalizedStringResource("Repeats", comment: "Replacement guide: the entry about the + and * symbols."),
                text: LocalizedStringResource("A plus sign means one or more of what comes just before it. An asterisk means none or more.", comment: "Replacement guide: what + and * mean in a regular expression."),
                example: Example(
                    kind: .text, isRegex: true,
                    english: Sample(find: "!+", replacement: "!", before: "Run!!!! They're here!!", after: "Run! They're here!"),
                    chinese: Sample(find: "！+", replacement: "！", before: "快跑！！！！他们来了！！", after: "快跑！他们来了！"))),
            Entry(
                id: "digit", symbols: "\\d",
                title: LocalizedStringResource("A Digit", comment: "Replacement guide: the entry about \\d."),
                text: LocalizedStringResource("A backslash and the letter d stand for one digit, 0 to 9.", comment: "Replacement guide: what \\d means in a regular expression."),
                example: Example(
                    kind: .text, isRegex: true,
                    english: Sample(
                        find: "Page \\d+", replacement: "", before: "He turned and left. Page 128",
                        after: "He turned and left."),
                    chinese: Sample(find: "第\\d+页", replacement: "", before: "他转身离开了。第128页", after: "他转身离开了。"))),
            Entry(
                id: "oneOf", symbols: "[ ]",
                title: LocalizedStringResource("One of These Characters", comment: "Replacement guide: the entry about [abc]."),
                text: LocalizedStringResource("Square brackets stand for one character out of those inside them.", comment: "Replacement guide: what [abc] means in a regular expression."),
                example: Example(
                    kind: .text, isRegex: true,
                    english: Sample(
                        find: "gr[ae]y", replacement: "gray", before: "A grey wolf and a gray fox.",
                        after: "A gray wolf and a gray fox."),
                    chinese: Sample(
                        find: "[帐账]号", replacement: "账号", before: "他的帐号被盗了，只好重新注册一个账号。",
                        after: "他的账号被盗了，只好重新注册一个账号。"))),
            Entry(
                id: "lineEnds", symbols: "^  $",
                title: LocalizedStringResource("Start and End of a Line", comment: "Replacement guide: the entry about ^ and $."),
                text: LocalizedStringResource("A caret stands for the start of a line and a dollar sign for its end. With both, a rule fits only a whole line. A line left empty goes away.", comment: "Replacement guide: what ^ and $ mean in a regular expression."),
                example: Example(
                    kind: .text, isRegex: true,
                    english: Sample(
                        find: "^Thanks for reading.*$", replacement: "",
                        before: "The rain had stopped.\nThanks for reading! Please rate this chapter.",
                        after: "The rain had stopped."),
                    chinese: Sample(find: "^PS：.*$", replacement: "", before: "雨停了。\nPS：求月票！", after: "雨停了。"))),
            Entry(
                id: "escape", symbols: "\\",
                title: LocalizedStringResource("The Symbol Itself", comment: "Replacement guide: the entry about the backslash before a symbol."),
                text: LocalizedStringResource("To find a symbol that has a special meaning, such as a period, an asterisk, a question mark or a bracket, put a backslash before it.", comment: "Replacement guide: escaping a symbol in a regular expression."),
                example: Example(
                    kind: .text, isRegex: true,
                    english: Sample(find: "\\.\\.\\.", replacement: "…", before: "Wait... what?", after: "Wait… what?"),
                    chinese: Sample(find: "\\.\\.\\.", replacement: "……", before: "这...怎么可能？", after: "这……怎么可能？"))),
        ])

    // MARK: - Advanced

    static let advanced = Part(
        id: "advanced",
        title: LocalizedStringResource("Advanced", comment: "Azure setup page 2 and the voice editor: the row that opens the Advanced options; their page's title."),
        introduction: nil,
        entries: [
            Entry(
                id: "groups", symbols: "( )  $1",
                title: LocalizedStringResource("Keep Part of What Was Found", comment: "Replacement guide: the entry about groups and $1."),
                text: LocalizedStringResource("Parentheses remember the part they enclose. In Replace With, $1 puts back the first remembered part and $2 the second.", comment: "Replacement guide: what ( ) and $1 mean."),
                example: Example(
                    kind: .text, isRegex: true,
                    english: Sample(
                        find: "Lv\\.(\\d+)", replacement: "Level $1", before: "A Lv.35 slime appeared.",
                        after: "A Level 35 slime appeared."),
                    chinese: Sample(find: "Lv\\.(\\d+)", replacement: "$1级", before: "一只Lv.35的史莱姆出现了。", after: "一只35级的史莱姆出现了。"))),
            Entry(
                id: "either", symbols: "|",
                title: LocalizedStringResource("Either One", comment: "Replacement guide: the entry about |."),
                text: LocalizedStringResource("A vertical bar means either what is on its left or what is on its right.", comment: "Replacement guide: what | means in a regular expression."),
                example: Example(
                    kind: .text, isRegex: true,
                    english: Sample(
                        find: "Sect Leader|Sect Head", replacement: "Sect Master",
                        before: "The Sect Leader rose. Everyone bowed to the Sect Head.",
                        after: "The Sect Master rose. Everyone bowed to the Sect Master."),
                    chinese: Sample(
                        find: "既使|即始", replacement: "即使", before: "既使天黑了，他也没有停下。即始如此，还是晚了一步。",
                        after: "即使天黑了，他也没有停下。即使如此，还是晚了一步。"))),
            Entry(
                id: "lazy", symbols: "*?",
                title: LocalizedStringResource("As Little as Possible", comment: "Replacement guide: the entry about the lazy *?."),
                text: LocalizedStringResource("An asterisk takes as much as it can. With a question mark after it, it stops at the first place that fits. Without the question mark here, everything from the first opening parenthesis to the last closing one would go.", comment: "Replacement guide: what *? means in a regular expression."),
                example: Example(
                    kind: .text, isRegex: true,
                    english: Sample(
                        find: "\\(T/N:.*?\\)", replacement: "", before: "He nodded(T/N: finally!) and left(T/N: again).",
                        after: "He nodded and left."),
                    chinese: Sample(find: "（求.*?）", replacement: "", before: "他点了点头（求推荐票），转身离开（求收藏）。", after: "他点了点头，转身离开。"))),
            Entry(
                id: "acrossLines", symbols: "[\\s\\S]*?",
                title: LocalizedStringResource("Across Several Paragraphs", comment: "Replacement guide: the entry about [\\s\\S]*? and removing a block of several paragraphs."),
                text: LocalizedStringResource("A period stops at the end of a line. The brackets here stand for any character at all, a line break too, so a rule can reach across paragraphs. This one removes a block that starts with one fixed line and ends with another, whatever is between them.", comment: "Replacement guide: matching across lines to remove a block of several paragraphs."),
                example: Example(
                    kind: .text, isRegex: true,
                    english: Sample(
                        find: "^Sponsored content$[\\s\\S]*?^End of sponsored content$", replacement: "",
                        before: "The gate opened.\nSponsored content\nRead faster in our app.\nDownload it today!\nEnd of sponsored content\nShe stepped inside.",
                        after: "The gate opened.\nShe stepped inside."),
                    chinese: Sample(
                        find: "^【广告开始】$[\\s\\S]*?^【广告结束】$", replacement: "",
                        before: "大门打开了。\n【广告开始】\n下载我们的App，看书更快。\n新用户免费领取礼包！\n【广告结束】\n她走了进去。",
                        after: "大门打开了。\n她走了进去。"))),
            Entry(
                id: "chapters", symbols: nil,
                title: LocalizedStringResource("Never Across Chapters", comment: "Replacement guide: an entry's title."),
                text: LocalizedStringResource("Each chapter is searched on its own. A rule never finds something that starts in one chapter and ends in the next.", comment: "Replacement guide: a match cannot cross a chapter."),
                example: nil),
            Entry(
                id: "slow", symbols: nil,
                title: LocalizedStringResource("Slow Expressions", comment: "Replacement guide: an entry's title."),
                text: LocalizedStringResource("Some expressions take a very long time on a long chapter. They are still applied in full, so the page and the voice wait for them, and the reader says that it is applying replacements. If the wait is too long, turn the rule off, or say more exactly what to find: fixed words at the start and the end help most.", comment: "Replacement guide: about expressions that take long. No rule is left out for being slow; the reader waits and shows “Applying replacements…”."),
                example: nil),
        ])
}
