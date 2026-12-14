import AppIntents
import Foundation
import Testing
@testable import NovelHere

/// Settings → Siri Shortcuts lists every Audiobook Move option as a sub-item (requests-9).
struct SiriMoveListTests {
    /// The steps first, each pair followed by Siri's step for it, then the fixed moves in
    /// `NavigateOption`'s order.
    @Test func theStepsComeFirstEachPairWithSiriStep() {
        #expect(SiriShortcutsView.moveItems == [
            .option(.goBack), .option(.goForward), .siriStep(.siriGo),
            .option(.bigStepBack), .option(.bigStepForward), .siriStep(.siriJump),
            .option(.lastSentence), .option(.nextSentence), .option(.repeatSentence),
            .option(.lastParagraph), .option(.nextParagraph), .option(.lastChapter), .option(.nextChapter),
        ])
    }

    /// Every option once, each with "Hey Siri, Audiobook" and its title, the words Siri
    /// indexes (`ShortcutCatalogTests.everyMovePhraseOnTheSiriPageIsIndexed`).
    @Test func everyMoveIsListedOnceWithItsPhrase() {
        let options = SiriShortcutsView.moveItems.compactMap { item -> NavigateOption? in
            if case .option(let option) = item { option } else { nil }
        }
        #expect(options.sorted { $0.rawValue < $1.rawValue } == NavigateOption.allCases.sorted { $0.rawValue < $1.rawValue })
        #expect(Set(options).count == options.count)
        for option in NavigateOption.allCases {
            let phrases = SiriShortcutsView.moves(SiriShortcutsView.title(option))
            #expect(phrases.count == 6)
            #expect(phrases[1].key == "“Hey Siri, NovelHere %@”")
            let phrase = phrases[0]
            #expect(phrase.key == "“Hey Siri, Audiobook %@”")
            let title = NavigateOption.caseDisplayRepresentations[option]?.title.key ?? ""
            #expect(!title.isEmpty)
            #expect(!title.hasPrefix("Audiobook"))
            #expect(SiriShortcutsView.title(option) == String(localized: NavigateOption.caseDisplayRepresentations[option]!.title))
        }
        #expect(NavigateOption.caseDisplayRepresentations[.bigStepBack]?.title.key == "Jump Back")
        #expect(NavigateOption.caseDisplayRepresentations[.bigStepForward]?.title.key == "Jump Forward")
    }
}
