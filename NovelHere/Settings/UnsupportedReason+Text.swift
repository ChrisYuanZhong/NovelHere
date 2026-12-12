import Foundation
import TTSConfig

// Why a config is saved but marked "暂不支持" (PLAN 5.2), in a few words for the config's row
// and the voice editor's status. The associated strings are diagnostics, not shown.
extension UnsupportedReason {
    var text: String {
        switch self {
        case .wrongClassName:
            String(localized: "This voice's format isn't supported.")
        case .malformed:
            String(localized: "The voice's settings are incomplete.")
        case .multipleSteps:
            String(localized: "Voices with several request steps aren't supported yet.")
        case .loginRequired:
            String(localized: "Voices that need a login aren't supported yet.")
        case .webView:
            String(localized: "Voices that use a web page aren't supported yet.")
        case .nonHTTPS:
            String(localized: "Only secure (https) addresses are supported.")
        case .notAzureHost, .notAzureEndpoint:
            String(localized: "Only Microsoft Azure speech services are supported for now.")
        case .notPOST, .parserNotDirectAudio, .unrecognizedDynScript, .notSSML, .unsupportedSSML,
             .unknownPlaceholder, .noTextPlaceholder:
            String(localized: "This kind of request isn't supported yet.")
        case .outputFormatNotMP3:
            String(localized: "This voice's audio format isn't supported yet.")
        }
    }
}
