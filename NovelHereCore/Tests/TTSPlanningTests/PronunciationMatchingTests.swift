import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

/// Decision 121, the pronunciations' side: a "Read As" regex is matched where the work can
/// be given up (`CompiledRule.apply(to:stoppingWhenCancelled:)`), and writes exactly what
/// `NSRegularExpression.stringByReplacingMatches`, which it stands in for, writes.
@Suite struct PronunciationMatchingTests {
    static func regex(_ pattern: String, _ template: String) -> ReplacementRule {
        ReplacementRule(pattern: pattern, replacement: template, isRegex: true)
    }

    /// What the speech path wrote before it could be stopped.
    static func reference(_ pattern: String, _ template: String, in text: String) throws -> String {
        let expression = try NSRegularExpression(pattern: pattern)
        return expression.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    static let texts = [
        "", "a", "第12章 风起，第3章 云涌。", "Hello hello HELLO, world.", "aaa bbb aaa", "他说：“走吧。”她没有回答……",
        "x", "xxax", "😀a😀b👨‍👩‍👧c", "e\u{301}cole école", "100$ and \\1 and $1", "  两端  有 空格  ", "长安长安长安",
        "line one\nline two", "ab12cd345", "A1b2C3",
    ]

    /// Patterns and templates of every kind a user may write: captures (`$0`, `$1`, `$10`
    /// with one group, a group that took no part), escapes (`\$`, `\\`, a backslash before a
    /// letter and at the end), matches of no text (`x*`, `^`, `$`, `\b`, a lookahead),
    /// case options, alternation, surrogate pairs and combining marks under `.`.
    static let cases: [(pattern: String, template: String)] = [
        ("第(\\d+)章", "第$1回"), ("第(\\d+)章", "$0$0"), ("第(\\d+)章", "$10"), ("(\\d)(\\d)?", "[$1|$2]"),
        ("(a)|(b)", "<$2$1>"), ("a", ""), ("a+", "\\$1"), ("a+", "\\\\"), ("a", "\\n"), ("a", "tail\\"), ("(a)", "$"),
        ("(a)", "$x"), ("(a)", "$1$1$1"), ("x*", "-"), ("^", ">"), ("$", "<"), ("\\b", "|"), ("(?=a)", "^"), ("a*?", "_"),
        ("hello", "bye"), ("(?i)hello", "bye"), ("(?i)HELLO", "[$0]"), ("[A-Z]", "($0)"), (".", "$0$0"), ("..", "<$0>"),
        ("\\s+", " "), ("长安", "常安"), ("(长)(安)", "$2$1"), ("[“”]", "\""), ("(?s).+", "all"), ("(?m)^line", "L"),
        ("\\d+", "#"), ("(\\p{Han})\\1", "$1"), ("e\u{301}", "E"), ("é", "E"), ("(😀)", "[$1]"), ("\\$", "USD"),
        ("(a)(b)?", "$2"), ("(?<word>[a-z]+)", "<$1>"), ("\\p{L}+", "w"),
    ]

    @Test func aRegexWritesWhatStringByReplacingMatchesWrites() throws {
        for (pattern, template) in Self.cases {
            let rule = try #require(CompiledRule(Self.regex(pattern, template)), "\(pattern)")
            for text in Self.texts {
                let expected = try Self.reference(pattern, template, in: text)
                #expect(
                    rule.apply(to: text, stoppingWhenCancelled: false) == expected,
                    "\(pattern) -> \(template) in \(text.debugDescription)")
                #expect(
                    rule.apply(to: text, stoppingWhenCancelled: true) == expected,
                    "\(pattern) -> \(template) in \(text.debugDescription), stopping")
            }
        }
    }

    /// The same over text made at random, with patterns that match often.
    @Test func aRegexWritesTheSameOverRandomText() throws {
        var rng = SplitMix64(seed: 121)
        let alphabet = Array("ab1 x长安，。😀\n")
        let cases = [("a|长", "[$0]"), ("x*", "-"), ("(\\d)|(b)", "$2$1!"), ("(.)\\1", "$1"), ("\\b", "|"), ("[ab]+", "")]
        for _ in 0..<200 {
            let text = String((0..<Int.random(in: 0...40, using: &rng)).map { _ in alphabet.randomElement(using: &rng)! })
            for (pattern, template) in cases {
                let rule = try #require(CompiledRule(Self.regex(pattern, template)))
                #expect(
                    rule.apply(to: text, stoppingWhenCancelled: true) == (try Self.reference(pattern, template, in: text)),
                    "\(pattern) in \(text.debugDescription)")
            }
        }
    }

    /// A literal pronunciation is compared as it always was: case-sensitive, no regex.
    @Test func aLiteralIsReplacedAsBefore() throws {
        let rule = try #require(CompiledRule(ReplacementRule(pattern: "a.c", replacement: "$1")))
        #expect(rule.apply(to: "abc a.c A.C a.ca.c", stoppingWhenCancelled: true) == "abc $1 A.C $1$1")
        #expect(!rule.isRegex)
    }

    /// Through the pipeline: the rules run in the user's order, each on what the one before
    /// left, and the stoppable path gives the text of the other.
    @Test func thePipelinesTwoPathsAgree() throws {
        let rules = [
            Self.regex("第(\\d+)章", "第$1回"), ReplacementRule(pattern: "回", replacement: "卷"), Self.regex("(?i)hello", "你好"),
            Self.regex("\\s*，\\s*", "， "), Self.regex("x*", ""),
        ]
        let pipeline = TTSTextPipeline(rules: rules)
        #expect(pipeline.hasRegexPronunciations)
        #expect(!TTSTextPipeline(rules: [rules[1]]).hasRegexPronunciations)
        #expect(!TTSTextPipeline(rules: [Self.regex("a", "b")].map { var rule = $0; rule.scope = .displayAndTTS; return rule }).hasRegexPronunciations)
        #expect(pipeline.ttsText(for: "第12章 HeLLo，world") == "第12卷 你好， world")
        #expect(TTSTextPipeline(rules: [rules[1], rules[0]]).ttsText(for: "第12章 回") == "第12回 卷")
        for text in Self.texts + ["第12章 HeLLo，world", "（本章完）", "……"] {
            #expect(try pipeline.ttsTextUnlessCancelled(for: text) == pipeline.ttsText(for: text), "\(text.debugDescription)")
        }

        var rng = SplitMix64(seed: 7)
        let text = randomChapterText(paragraphs: 12, using: &rng)
        let sentences = SentenceSplitter().sentences(in: text)
        #expect(try pipeline.prepareUnlessCancelled(sentences, in: text) == pipeline.prepare(sentences, in: text))
    }

    /// A pattern that passes validation and does not end on one sentence is stopped by
    /// canceling the task, inside the one attempt it never gets out of.
    ///
    /// The time limit only ends a run in which the matching did not stop. It is long for the
    /// reason `TextReplacerTests.aRunawayRegexStopsWhenItsTaskIsCanceled`'s is: this target's
    /// simulations run beside it and fill every core, and on a busy machine the test waited
    /// over two minutes for its turn after the sleep, with the matching then stopped in under
    /// two milliseconds. How fast it stops is checked below.
    @Test(.timeLimit(.minutes(5))) func aPronunciationThatWouldNotEndStopsWithItsTask() async throws {
        let slow = Self.regex("(.+)+x", "y")
        try slow.validate()
        let pipeline = TTSTextPipeline(rules: [slow])
        let sentence = String(repeating: "啊", count: 60) + "。"
        let sentences = SentenceSplitter().sentences(in: sentence)
        let one = Task.detached { () -> Bool in
            (try? pipeline.ttsTextUnlessCancelled(for: sentence)) == nil
        }
        let chapter = Task.detached { () -> Bool in
            (try? pipeline.prepareUnlessCancelled(sentences, in: sentence)) == nil
        }
        // Time for both to be deep in the sentence.
        try await Task.sleep(for: .milliseconds(100))
        let clock = ContinuousClock()
        let canceled = clock.now
        one.cancel()
        chapter.cancel()
        #expect(await one.value)
        #expect(await chapter.value)
        #expect(clock.now - canceled < .seconds(5))
        print("decision 121: a runaway pronunciation stopped \(clock.now - canceled) after its task was canceled")
    }

    /// Canceled already: nothing is matched, also with literal rules alone, which never
    /// ask by themselves.
    @Test func aCanceledTaskPreparesNothing() async {
        let pipeline = TTSTextPipeline(rules: [ReplacementRule(pattern: "甲", replacement: "乙")])
        let text = "甲。乙。"
        let sentences = SentenceSplitter().sentences(in: text)
        let task = Task.detached { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            return (try? pipeline.prepareUnlessCancelled(sentences, in: text)) == nil
        }
        #expect(await task.value)
        // `prepare` itself runs to its end whatever happens to the task.
        let whole = Task.detached { () -> [TTSSentence] in
            withUnsafeCurrentTask { $0?.cancel() }
            return pipeline.prepare(sentences, in: text)
        }
        let prepared = await whole.value
        #expect(prepared == pipeline.prepare(sentences, in: text))
        #expect(prepared.map(\.ttsText).joined().contains("乙"))
        #expect(!prepared.map(\.ttsText).joined().contains("甲"))
    }
}
