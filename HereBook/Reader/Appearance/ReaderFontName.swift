import CoreModel
import Foundation
import ReaderFonts

/// How the sheets name a reader font: "System Font", a family by its localized name, an
/// imported face by its full name. A family or face that is gone is named as stored (the
/// reader sets the system font for it meanwhile); one of Apple's families not on the device
/// by its catalog name (STKaiti and STSong too, decision 79). The word for a font that can't be used now goes beside it
/// (design-2 §5.3).
enum ReaderFontName {
    static func of(_ font: ReaderFont, imported: [ImportedFont]) -> String {
        switch font {
        case .system:
            String(localized: "System Font")
        case .family(let name):
            InstalledFontFamily(name: name)?.displayName ?? AppleChineseFonts.appleFont(family: name)?.displayName ?? name
        case .imported(let postScriptName):
            imported.first { $0.postScriptName == postScriptName }?.displayName ?? postScriptName
        }
    }

    /// "Not Downloaded" or "Unavailable" for a font the page can't use now; nil otherwise.
    static func word(for availability: ReaderFontAvailability) -> String? {
        switch availability {
        case .available:
            nil
        case .notDownloaded:
            String(localized: "Not Downloaded", comment: "Beside the reader's font when it is one of Apple's downloadable fonts and not on the device (purged, or not downloaded yet); the page shows the system font meanwhile (未下载).")
        case .unavailable:
            String(localized: "Unavailable", comment: "Beside the reader's font when the system no longer has that family; the page shows the system font meanwhile (不可用).")
        }
    }
}
