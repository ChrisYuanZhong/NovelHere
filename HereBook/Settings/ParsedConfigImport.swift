import Foundation
import Listening

/// A parsed config file on its way to the confirmation screen. `ConfigImportPreview` is
/// neither identifiable nor hashable; presenting and pushing it needs both.
struct ParsedConfigImport: Identifiable, Hashable {
    let id = UUID()
    let preview: ConfigImportPreview

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

extension HereBookServices {
    /// Parses a `.json` file picked with the file importer, which hands out a
    /// security-scoped URL: it is opened for reading here, as the facade expects.
    func previewConfigImport(pickedFile url: URL) throws(ConfigImportFailure) -> ParsedConfigImport {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        return ParsedConfigImport(preview: try previewConfigImport(fileAt: url))
    }
}
