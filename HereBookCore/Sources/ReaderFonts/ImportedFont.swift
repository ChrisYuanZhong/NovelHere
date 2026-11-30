import CoreText
import Foundation

/// One face of a font file the user imported (PLAN 4.5: imported TTF/OTF; 11:
/// Application Support/Fonts). A collection (TTC, OTC) holds several faces in one file.
public struct ImportedFont: Sendable, Hashable, Identifiable {
    /// What `ReaderFont.imported(postScriptName:)` names and `UIFont(name:size:)` takes.
    public var postScriptName: String
    public var familyName: String
    /// The face's full name as the font gives it, for a list.
    public var displayName: String
    /// The file under the library's root that holds the face.
    public var fileName: String

    public var id: String { postScriptName }

    public init(postScriptName: String, familyName: String, displayName: String, fileName: String) {
        self.postScriptName = postScriptName
        self.familyName = familyName
        self.displayName = displayName
        self.fileName = fileName
    }

    /// The faces CoreText reads in a file, in the file's order; empty for a file that is no
    /// font CoreText can use.
    static func faces(inFileAt url: URL) -> [ImportedFont] {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] else {
            return []
        }
        return descriptors.compactMap { descriptor in
            guard let postScriptName = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String,
                  !postScriptName.isEmpty else { return nil }
            let family = CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute) as? String
            let display = CTFontDescriptorCopyAttribute(descriptor, kCTFontDisplayNameAttribute) as? String
            return ImportedFont(
                postScriptName: postScriptName, familyName: family ?? postScriptName,
                displayName: display ?? postScriptName, fileName: url.lastPathComponent)
        }
    }
}

/// Why a font could not be imported or removed. Typed; the app localises.
public enum FontImportFailure: Error, Equatable, Sendable {
    /// The picked file could not be read or copied.
    case unreadableFile
    /// The file is not a TrueType or OpenType font (or collection) CoreText can use.
    case notAFont
    /// A face of the file is imported already (by PostScript name); nothing was added.
    case duplicate(postScriptName: String)
    /// CoreText would not make the font available to the app; nothing was added.
    case registrationFailed
    /// The font file could not be removed.
    case removalFailed
}
