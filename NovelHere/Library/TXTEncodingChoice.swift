import Foundation
import TXTImport

/// The encodings offered when a TXT file's could not be told (PLAN 4.2 "manual override"):
/// the importer's own list, `TXTEncoding.manualChoices`, under the names people know them
/// by. The system names the Unicode ones ("Unicode (UTF-8)"); it has no name for the two
/// Chinese encodings, so those are the app's.
struct TXTEncodingChoice: Identifiable {
    let encoding: String.Encoding
    var id: UInt { encoding.rawValue }

    static let all = TXTEncoding.manualChoices.map(TXTEncodingChoice.init)

    var name: String {
        switch encoding {
        case TXTEncoding.gb18030: String(localized: "Simplified Chinese (GB 18030)")
        case TXTEncoding.big5: String(localized: "Traditional Chinese (Big5)")
        default: String.localizedName(of: encoding)
        }
    }
}
