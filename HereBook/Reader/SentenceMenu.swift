import UIKit

/// What the menu over a long-pressed sentence or paragraph offers (PLAN 4.5 selection:
/// 从这里朗读 / 拷贝 / 书签 / 查询).
enum SentenceAction: CaseIterable {
    /// 从这里朗读: listen from the selection's first character.
    case readFromHere
    /// 拷贝.
    case copy
    /// 书签: a bookmark at the selection's first character.
    case bookmark
    /// 查询: the system's dictionary (`LookUpView`).
    case lookUp

    var title: String {
        switch self {
        case .readFromHere: String(localized: "Read from Here")
        case .copy: String(localized: "Copy")
        case .bookmark: String(localized: "Bookmark", comment: "Sentence menu: add a bookmark at this sentence (书签).")
        case .lookUp: String(localized: "Look Up", comment: "Sentence menu: look the selection up in the dictionary (查询).")
        }
    }

    var symbolName: String {
        switch self {
        case .readFromHere: "play"
        case .copy: "doc.on.doc"
        case .bookmark: "bookmark"
        case .lookUp: "character.book.closed"
        }
    }
}

enum SentenceMenu {
    /// The edit menu's contents; `perform` gets the action chosen. The caller binds it to
    /// the text the menu was made over.
    static func menu(_ perform: @escaping (SentenceAction) -> Void) -> UIMenu {
        UIMenu(
            children: SentenceAction.allCases.map { action in
                UIAction(title: action.title, image: UIImage(systemName: action.symbolName)) { _ in perform(action) }
            })
    }
}
