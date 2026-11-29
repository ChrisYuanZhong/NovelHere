import Foundation
import TTSConfig

// Why a config is saved but marked "暂不支持" (PLAN 5.2), in a few words for the config's row,
// its detail and the import confirmation. The associated strings are diagnostics, not shown.
extension UnsupportedReason {
    var text: String {
        switch self {
        case .wrongClassName:
            String(localized: "This isn't a voice configuration.")
        case .malformed:
            String(localized: "The configuration is incomplete.")
        case .multipleSteps:
            String(localized: "Configurations with several request steps aren't supported yet.")
        case .loginRequired:
            String(localized: "Configurations that need a login aren't supported yet.")
        case .webView:
            String(localized: "Configurations that use a web page aren't supported yet.")
        case .nonHTTPS:
            String(localized: "Only secure (https) addresses are supported.")
        case .notAzureHost, .notAzureEndpoint:
            String(localized: "Only Microsoft Azure speech services are supported for now.")
        case .notPOST, .parserNotDirectAudio, .unrecognisedDynScript, .notSSML, .unsupportedSSML,
             .unknownPlaceholder, .noTextPlaceholder:
            String(localized: "This kind of request isn't supported yet.")
        }
    }
}
