import AppIntents
import ListeningCoordinator

/// The options of PLAN 8's `Navigate` shortcut ("Audiobook go back", "听书上一章"): named
/// moves only; how far 后退 / 前进 and 大步后退 / 大步前进 go is set in 跳转步长, never
/// spoken.
///
/// Each title carries the "Audiobook" / 听书 prefix (requests-4 decision 22), because the
/// Shortcuts app and Spotlight title an option's tile with the option's title alone
/// ("Audiobook Last Paragraph"). The plain name is the synonym, which is what Siri
/// listens for inside the phrases ("Audiobook last paragraph" is the app name and the
/// synonym), and what the Siri Shortcuts page lists (`SiriShortcutsView`).
enum NavigateOption: String, AppEnum {
    case goBack, goForward, bigStepBack, bigStepForward
    case lastSentence, nextSentence, repeatSentence
    case lastParagraph, nextParagraph
    case lastChapter, nextChapter

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Move"

    static let caseDisplayRepresentations: [NavigateOption: DisplayRepresentation] = [
        .goBack: DisplayRepresentation(title: "Audiobook Go Back", synonyms: ["Go Back"]),
        .goForward: DisplayRepresentation(title: "Audiobook Go Forward", synonyms: ["Go Forward"]),
        .bigStepBack: DisplayRepresentation(title: "Audiobook Big Step Back", synonyms: ["Big Step Back"]),
        .bigStepForward: DisplayRepresentation(title: "Audiobook Big Step Forward", synonyms: ["Big Step Forward"]),
        .lastSentence: DisplayRepresentation(title: "Audiobook Last Sentence", synonyms: ["Last Sentence"]),
        .nextSentence: DisplayRepresentation(title: "Audiobook Next Sentence", synonyms: ["Next Sentence"]),
        .repeatSentence: DisplayRepresentation(title: "Audiobook Repeat Sentence", synonyms: ["Repeat Sentence"]),
        .lastParagraph: DisplayRepresentation(title: "Audiobook Last Paragraph", synonyms: ["Last Paragraph"]),
        .nextParagraph: DisplayRepresentation(title: "Audiobook Next Paragraph", synonyms: ["Next Paragraph"]),
        .lastChapter: DisplayRepresentation(title: "Audiobook Last Chapter", synonyms: ["Last Chapter"]),
        .nextChapter: DisplayRepresentation(title: "Audiobook Next Chapter", synonyms: ["Next Chapter"]),
    ]

    /// The coordinator's action of the same name.
    var action: NavigateAction {
        switch self {
        case .goBack: .goBack
        case .goForward: .goForward
        case .bigStepBack: .bigStepBack
        case .bigStepForward: .bigStepForward
        case .lastSentence: .lastSentence
        case .nextSentence: .nextSentence
        case .repeatSentence: .repeatSentence
        case .lastParagraph: .lastParagraph
        case .nextParagraph: .nextParagraph
        case .lastChapter: .lastChapter
        case .nextChapter: .nextChapter
        }
    }
}
