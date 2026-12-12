import Foundation
import Listening
import Storage

// The launch failure screen's text (`NovelHereServices.launch`). Nothing here suggests
// starting over with an empty library: that would delete audio counted against quota.
extension LaunchError {
    var message: String {
        switch self {
        case .database(let error):
            error.message
        case .audioStore:
            String(localized: "The stored audio couldn't be checked.")
        case .fileSystem(let code):
            String(localized: "NovelHere's folders couldn't be created (error \(code)).")
        }
    }
}
