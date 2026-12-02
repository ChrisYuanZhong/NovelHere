import BookLibrary
import CoreModel
import Foundation
import Listening

// How every screen words a failed book import or deletion, so the library, the "Open in"
// handler and any later re-import say the same thing (PLAN 4.3 for the DRM wording).
extension BookImportFailure {
    var message: String {
        switch self {
        case .unreadable:
            String(localized: "The file couldn't be read.")
        case .unsupportedFormat:
            String(localized: "HereBook can open TXT, EPUB, MOBI, AZW3, PDF, FB2, DOCX, RTF, HTML and Markdown books.")
        case .drmProtected:
            String(localized: "This book is locked with DRM or a password and can't be opened.")
        case .corrupt:
            String(localized: "The file is damaged.")
        case .tooLarge(let limitBytes):
            String(localized: "The file is larger than \(ByteCountText.string(limitBytes)), the most HereBook can import.")
        case .encodingUndetermined:
            String(localized: "The text encoding couldn't be recognized. Choose an encoding and import the book again.")
        case .noText:
            String(localized: "The book has no text.")
        case .scannedPDF:
            String(localized: "This PDF is pictures of pages, like a scan, with no text to read. HereBook can't recognize text in pictures.")
        case .canceled:
            String(localized: "The import was canceled.")
        case .storage:
            String(localized: "The book couldn't be saved to the library.")
        case .unknownBook:
            String(localized: "The book is no longer in the library.")
        case .fileSystem(let code):
            String(localized: "The book's files couldn't be written (error \(code)).")
        }
    }
}

extension BookDeletionFailure {
    var message: String {
        switch self {
        case .audio:
            String(localized: "The book's audio couldn't be removed, so nothing was deleted.")
        case .catalog:
            String(localized: "The book's audio was removed, but the book couldn't be taken off the shelf.")
        }
    }
}

extension BookReplacementFailure {
    var message: String {
        switch self {
        case .importing(let failure):
            failure.message
        case .removingCopy:
            String(localized: "The book now has the new file, but the new copy couldn't be taken off the shelf.")
        }
    }
}
