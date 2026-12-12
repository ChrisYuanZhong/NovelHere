import AppIntents
import ListeningCoordinator

/// Where PLAN 8's `PlayBook` starts a book: 继续 / 本章开头 / 全书开头.
enum PlayFromOption: String, AppEnum {
    case whereLeftOff, chapterStart, bookStart

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Start"

    static let caseDisplayRepresentations: [PlayFromOption: DisplayRepresentation] = [
        .whereLeftOff: "Where I Left Off",
        .chapterStart: "Start of Chapter",
        .bookStart: "Start of Book",
    ]

    var openPosition: OpenPosition {
        switch self {
        case .whereLeftOff: .resume
        case .chapterStart: .chapterStart
        case .bookStart: .bookStart
        }
    }
}
