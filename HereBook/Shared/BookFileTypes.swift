import UniformTypeIdentifiers

/// The kinds of file the library's file picker offers (decision 72). MOBI, AZW3 and FB2 have
/// no system type: their types are the ones Info.plist imports, or another app's for the
/// same extension, so they are looked up by extension.
enum BookFileTypes {
    static let importable: [UTType] = {
        var types: [UTType] = [.plainText, .epub, .pdf, .rtf, .html]
        // Word's macro-enabled documents and its templates are read as DOCX (PLAN 4.9).
        for ext in ["xhtml", "docx", "docm", "dotx", "dotm", "md", "markdown", "mobi", "azw3", "fb2"] {
            if let type = UTType(filenameExtension: ext, conformingTo: .data), !types.contains(type) {
                types.append(type)
            }
        }
        // FB2 books are often zipped (`.fb2.zip`); the library refuses an archive that holds
        // no book.
        types.append(.zip)
        return types
    }()
}
