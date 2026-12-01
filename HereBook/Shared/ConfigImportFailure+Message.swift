import Foundation
import Listening

// How a screen words a failed config change (PLAN 5.1): in the app, removing a voice; the
// import cases serve the DEBUG `-HBImportConfig` (JSON import left the UI, decision 25).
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
