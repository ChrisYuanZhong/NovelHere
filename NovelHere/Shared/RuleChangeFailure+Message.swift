import Foundation
import Listening
import TTSPlanning

// How the Replacements page words a rule change that could not be made (decision 121).
extension RuleChangeFailure {
    var message: String {
        switch self {
        case .invalidRule(.emptyPattern): ReplacementText.message(.emptyFind)
        case .invalidRule(.invalidRegex): ReplacementText.message(.invalidRegex)
        case .storage(let error): error.message
        case .audioStore:
            String(localized: "The change was saved, but the stored audio couldn't be read.", comment: "Replacements: a rule was saved, but removing the audio it replaces failed.")
        }
    }
}
