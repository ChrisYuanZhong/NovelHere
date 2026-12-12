import CoreModel
import Foundation
import Testing
import TTSPlanning
@testable import NovelHere

/// The replacement guide's examples (decision 121): each is a rule the editor would save,
/// and its "after" is what the library's own replacer makes of its "before".
@MainActor struct ReplacementGuideTests {
    static let languages = ["en", "zh-Hans"]

    /// Every example of the guide, in each language, named by its entry.
    static var examples: [(name: String, language: String, example: ReplacementGuide.Example)] {
        ReplacementGuide.parts.flatMap(\.entries).flatMap { entry in
            languages.compactMap { language in
                entry.example.map { ("\(entry.id) (\(language))", language, $0) }
            }
        }
    }

    /// The passage with the rule applied, as the library applies a text rule to a chapter.
    /// A pronunciation is matched in the same way in what is read aloud; it is run here as a
    /// text rule, which shows what the voice is given.
    static func applied(_ example: ReplacementGuide.Example, _ sample: ReplacementGuide.Sample) -> String {
        let rule = ReplacementRule(
            pattern: sample.find, replacement: sample.replacement, isRegex: example.isRegex, scope: .displayAndTTS,
            bookID: "book")
        let replacer = TextReplacer(rules: [rule], bookID: "book")
        return replacer.apply(to: ChapterContent(title: "", text: sample.before)).chapter.content.text
    }

    @Test func everyExampleCanBeSaved() {
        #expect(Self.examples.count >= 20)
        for (name, language, example) in Self.examples {
            let sample = example.sample(appLanguage: language)
            let draft = example.draft(appLanguage: language)
            #expect(draft.problem() == nil, "\(name)")
            #expect(draft.find == sample.find, "\(name)")
            #expect(draft.replacement == sample.replacement, "\(name)")
            #expect(draft.kind == example.kind, "\(name)")
            #expect(draft.isRegex == example.isRegex, "\(name)")
            #expect(draft.isEnabled, "\(name)")
        }
    }

    @Test func everyExampleDoesWhatItShows() {
        for (name, language, example) in Self.examples {
            let sample = example.sample(appLanguage: language)
            #expect(sample.before != sample.after, "\(name)")
            #expect(Self.applied(example, sample) == sample.after, "\(name)")
        }
    }

    /// The count the editor would show for an example in its own passage is not zero.
    @Test func everyExampleMatchesInItsPassage() {
        for (name, language, example) in Self.examples {
            let rule = example.draft(appLanguage: language).rule(id: UUID(), bookID: "book")
            let passage = example.sample(appLanguage: language).before
            #expect((TextReplacer.matchCount(of: rule, in: passage) ?? 0) > 0, "\(name)")
        }
    }

    /// Try This and the checkmark save an example for the whole book as it stands, so one
    /// that deletes is tied to fixed words: after its symbols are taken away, at least one
    /// letter of plain text is left in Find. A bare `\\d+` or `\\(.*?\\)` with nothing in
    /// Replace With would take every number or every parenthesis out of the book.
    @Test func noExampleThatDeletesIsLooseEnoughToHarmABook() {
        var deleting = 0
        for (name, language, example) in Self.examples {
            let sample = example.sample(appLanguage: language)
            guard example.isRegex, sample.replacement.isEmpty else { continue }
            deleting += 1
            #expect(!Self.fixedLetters(of: sample.find).isEmpty, "\(name): \(sample.find)")
        }
        #expect(deleting >= 8)
        #expect(Self.fixedLetters(of: "\\d+").isEmpty)
        #expect(Self.fixedLetters(of: "\\(.*?\\)").isEmpty)
        #expect(Self.fixedLetters(of: "（.*?）").isEmpty)
        #expect(Self.fixedLetters(of: "[0-9a-z]+").isEmpty)
        #expect(Self.fixedLetters(of: "Page \\d+") == "Page")
        #expect(Self.fixedLetters(of: "（求.*?）") == "求")
    }

    /// An expression's plain letters: those that are not part of an escape and do not stand
    /// in square brackets.
    static func fixedLetters(of expression: String) -> String {
        var text = ""
        var isEscaped = false
        var isInBrackets = false
        for character in expression {
            if isEscaped {
                isEscaped = false
            } else if character == "\\" {
                isEscaped = true
            } else if character == "[" {
                isInBrackets = true
            } else if character == "]" {
                isInBrackets = false
            } else if !isInBrackets, character.isLetter {
                text.append(character)
            }
        }
        return text
    }

    /// The guide's people are a surname with a title, never a full name: no example can be
    /// read as naming a character of an existing novel, a translator or a product.
    @Test func noExampleNamesAnyone() {
        let names = ["Xiao Yan", "Shyow Yen", "Lin Feng", "Lin Fung", "Ling Feng", "林枫", "林峰", "林锋", "单雄", "Moonlight"]
        for (name, language, example) in Self.examples {
            let sample = example.sample(appLanguage: language)
            for text in [sample.find, sample.replacement, sample.before, sample.after] {
                #expect(!names.contains { text.contains($0) }, "\(name): \(text)")
            }
        }
    }

    /// The example Try This opened goes with the guide: none is left to open again with the
    /// next guide, where a save would write over the rule saved from it.
    @Test func theTriedExampleGoesWithTheGuide() throws {
        let example = try #require(ReplacementGuide.basics.entries.first?.example)
        let target = ReplacementEditorView.Target.new(example.draft(appLanguage: "en"))
        #expect(ReplacementList.tried(target, guideShows: true) == target)
        #expect(ReplacementList.tried(target, guideShows: false) == nil)
        #expect(ReplacementList.tried(nil, guideShows: true) == nil)
    }

    /// The two languages' examples are not the same text.
    @Test func eachLanguageHasItsOwnPassage() {
        for entry in ReplacementGuide.parts.flatMap(\.entries) {
            guard let example = entry.example else { continue }
            #expect(example.english.before != example.chinese.before, "\(entry.id)")
        }
    }

    /// An example with a symbol in it is one with Regular Expression on, and the plain ones
    /// mean their symbols as written.
    @Test func plainExamplesAreNotExpressions() {
        for part in ReplacementGuide.parts {
            for entry in part.entries {
                guard let example = entry.example else { continue }
                #expect(example.isRegex == (part.id != "basics"), "\(entry.id)")
            }
        }
    }

    @Test func theGuideCoversDeletingAndABlockOfSeveralParagraphs() throws {
        let entries = ReplacementGuide.parts.flatMap(\.entries)
        let deleting = try #require(entries.first { $0.id == "delete" }?.example)
        #expect(deleting.english.replacement.isEmpty)
        #expect(deleting.chinese.replacement.isEmpty)
        let block = try #require(entries.first { $0.id == "acrossLines" }?.example)
        for sample in [block.english, block.chinese] {
            #expect(sample.replacement.isEmpty)
            // A first line, a block of four paragraphs and a last line: the block goes whole.
            #expect(sample.before.split(separator: "\n").count == 6)
            #expect(sample.after.split(separator: "\n").count == 2)
        }
    }

    @Test func thePartsAreBasicsThenAdvanced() {
        #expect(ReplacementGuide.parts.map(\.id) == ["basics", "expressionBasics", "advanced"])
        let ids = ReplacementGuide.parts.flatMap(\.entries).map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func chineseExamplesAreForAChineseApp() {
        #expect(ReplacementGuide.usesChinese(appLanguage: "zh-Hans"))
        #expect(!ReplacementGuide.usesChinese(appLanguage: "en"))
    }
}
