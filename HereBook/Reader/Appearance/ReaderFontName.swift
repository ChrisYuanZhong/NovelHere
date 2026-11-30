import CoreModel
import Foundation
import ReaderFonts

/// How the sheets name a reader font: "System Font", a family by its localised name, an
/// imported face by its full name. A family or face that is gone is named as stored (the
/// reader sets the system font for it meanwhile).
enum ReaderFontName {
    static func of(_ font: ReaderFont, imported: [ImportedFont]) -> String {
        switch font {
        case .system:
            String(localized: "System Font")
        case .family(let name):
            InstalledFontFamily(name: name)?.displayName ?? name
        case .imported(let postScriptName):
            imported.first { $0.postScriptName == postScriptName }?.displayName ?? postScriptName
        }
    }
}
