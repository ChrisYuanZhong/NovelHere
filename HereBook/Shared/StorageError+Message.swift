import Foundation
import Storage

// How every screen words a failed read or write of the database.
extension StorageError {
    var message: String {
        switch self {
        case .duplicate:
            String(localized: "This is already saved.")
        case .notFound:
            String(localized: "This item no longer exists.")
        case .unknownBook:
            String(localized: "The book is no longer in the library.")
        case .invalidChapters:
            String(localized: "The book's chapters couldn't be saved.")
        case .unredactedSecret:
            String(localized: "The configuration still contains something that looks like a key.")
        case .invalidKeyFingerprint, .invalidValue:
            String(localized: "This value can't be saved.")
        case .corruptRow:
            String(localized: "Some saved data couldn't be read.")
        case .newerSchema:
            String(localized: "This library was saved by a newer version of HereBook. Update the app to open it.")
        case .cancelled:
            String(localized: "The change was cancelled.")
        case .database(let code):
            String(localized: "The library database couldn't be read or written (error \(Int(code))).")
        case .file(let code):
            String(localized: "The library's folder couldn't be created (error \(code)).")
        }
    }
}
