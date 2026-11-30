import AppIntents
import ListeningCoordinator

/// The options of PLAN 8's `Navigate` shortcut ("Audiobook go back", "听书上一章"): named
/// moves only; how far 后退 / 前进 and 大步后退 / 大步前进 go is set in 跳转步长, never
/// spoken. The titles are what Siri listens for, so they are the plan's words.
enum NavigateOption: String, AppEnum {
    case goBack, goForward, bigStepBack, bigStepForward
    case lastSentence, nextSentence, repeatSentence
    case lastParagraph, nextParagraph
    case lastChapter, nextChapter

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Move"

    static let caseDisplayRepresentations: [NavigateOption: DisplayRepresentation] = [
        .goBack: "Go Back",
        .goForward: "Go Forward",
        .bigStepBack: "Big Step Back",
        .bigStepForward: "Big Step Forward",
        .lastSentence: "Last Sentence",
        .nextSentence: "Next Sentence",
        .repeatSentence: "Repeat Sentence",
        .lastParagraph: "Last Paragraph",
        .nextParagraph: "Next Paragraph",
        .lastChapter: "Last Chapter",
        .nextChapter: "Next Chapter",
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
