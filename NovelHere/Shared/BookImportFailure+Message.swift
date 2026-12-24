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
            String(localized: "NovelHere can open TXT, EPUB, MOBI, AZW3, PDF, FB2, DOCX, RTF, HTML and Markdown books.")
        case .drmProtected:
            String(localized: "This book is protected by DRM and can't be opened.")
        case .passwordProtected:
            String(
                localized: "The file is locked with a password and can't be opened.",
                comment: "An import refused: a PDF or Word document encrypted with a password (PLAN 4.8, 4.9). NovelHere does not ask for the password.")
        case .corrupt:
            String(localized: "The file is damaged.")
        case .tooLarge(let limitBytes):
            String(localized: "The file is larger than \(ByteCountText.string(limitBytes)), the most NovelHere can import.")
        case .tooLong:
            // A limit other than the file's size: characters, runs of formatting, a PDF's
            // 10,000 pages.
            String(localized: "The book is too long for NovelHere to import.")
        case .encodingUndetermined:
            String(localized: "The text encoding couldn't be recognized. Choose an encoding and import the book again.")
        case .noText:
            String(localized: "The book has no text.")
        case .scannedPDF:
            String(localized: "Import this scanned PDF with text recognition.")
        case .recognitionFailed(let page):
            String(localized: "Couldn't recognize page \(page). Try again to continue from this page.")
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
