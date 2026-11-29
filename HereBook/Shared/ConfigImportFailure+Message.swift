import Foundation
import Listening

// How every screen words a failed config import or edit (PLAN 5.1).
extension ConfigImportFailure {
    var message: String {
        switch self {
        case .invalidJSON:
            String(localized: "This isn't valid JSON.")
        case .notObjectOrArray, .noConfigs:
            String(localized: "No voice configuration was found.")
        case .unreadableFile:
            String(localized: "The file couldn't be read.")
        case .secretStoreFailed:
            String(localized: "The key couldn't be saved in the Keychain.")
        case .secretRemovalFailed:
            String(localized: "The key couldn't be deleted from the Keychain, so the configuration was kept. Try again.")
        case .suspectedSecret:
            String(localized: "The configuration still contains something that looks like a key. It can be imported without those values.")
        case .storage(let error):
            error.message
        }
    }
}
