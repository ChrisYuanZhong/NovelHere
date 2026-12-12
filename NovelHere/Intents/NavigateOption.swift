import AppIntents
import ListeningCoordinator

/// The options of PLAN 8's `Navigate` shortcut ("Audiobook go back", "听书上一章"): named
/// moves only; how far 后退 / 前进 and 跳回 / 跳过 go is set in 跳转步长 (Siri's own steps,
/// requests-9), never spoken.
///
/// A title is the words said after the app name: the phrases ("\(.applicationName)
/// \(\.$move)") are expanded with each case's title only, never its synonyms (see
/// Metadata.appintents/root.ssu.yaml in a build), so no title may begin with an app name
/// (requests-9: "Audiobook Last Paragraph" was indexed as "Audiobook Audiobook Last
/// Paragraph", and Siri never matched what the owner said). The Shortcuts app titles each
/// option's tile with the same words, and the Siri Shortcuts page builds each option's
/// phrase from them (`SiriShortcutsView.phrase(_:)`). Raw values never change: personal
/// shortcuts store them (`bigStepBack` is Jump Back, "Big Step" before requests-9).
enum NavigateOption: String, AppEnum {
    case goBack, goForward, bigStepBack, bigStepForward
    case lastSentence, nextSentence, repeatSentence
    case lastParagraph, nextParagraph
    case lastChapter, nextChapter

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Move"

    static let caseDisplayRepresentations: [NavigateOption: DisplayRepresentation] = [
        .goBack: "Go Back",
        .goForward: "Go Forward",
        .bigStepBack: "Jump Back",
        .bigStepForward: "Jump Forward",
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
