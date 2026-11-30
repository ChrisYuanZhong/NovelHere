import AppIntents
import TTSPlanning

/// The units of PLAN 8's `Seek` action: 句 / 段 / 字 / 词 / 秒 / 分钟 / 章. Seconds and
/// minutes are listening time at the current speed; 词 is 字 in Chinese text (PLAN 6.11).
/// The titles are lower case: the Shortcuts app shows them inside the sentence "Skip back
/// 3 sentences".
enum SeekUnitOption: String, AppEnum {
    case sentences, paragraphs, characters, words, seconds, minutes, chapters

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Unit"

    static let caseDisplayRepresentations: [SeekUnitOption: DisplayRepresentation] = [
        .sentences: "sentences",
        .paragraphs: "paragraphs",
        .characters: "characters",
        .words: "words",
        .seconds: "seconds",
        .minutes: "minutes",
        .chapters: "chapters",
    ]

    var unit: SeekUnit {
        switch self {
        case .sentences: .sentence
        case .paragraphs: .paragraph
        case .characters: .character
        case .words: .word
        case .seconds: .second
        case .minutes: .minute
        case .chapters: .chapter
        }
    }
}

/// Back or forward, for `Seek`.
enum SeekDirectionOption: String, AppEnum {
    case back, forward

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Direction"

    static let caseDisplayRepresentations: [SeekDirectionOption: DisplayRepresentation] = [
        .back: "back",
        .forward: "forward",
    ]

    var direction: SeekDirection {
        switch self {
        case .back: .backward
        case .forward: .forward
        }
    }
}
