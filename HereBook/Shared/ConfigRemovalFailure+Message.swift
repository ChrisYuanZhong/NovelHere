import Foundation
import Listening

// How a screen words a failed removal of a voice (the voice list's swipe, a voice v1
// can't use).
extension ConfigRemovalFailure {
    var message: String {
        switch self {
        case .secretRemovalFailed:
            String(localized: "The key couldn't be deleted from the Keychain, so the configuration was kept. Try again.")
        case .storage(let error):
            error.message
        }
    }
}
