import CoreModel
import EPUBImport
import Foundation

/// A Word document (Office Open XML, `.docx`, and its template and macro-enabled forms) read
/// as a book (decision 72).
///
/// The main document is read whole by `init` and its chapters converted there (a long
/// novel is a few MB of text): paragraphs in a heading style start chapters, or, in a
/// document without them, the TXT importer's chapter headings (`DOCXChapterPlanner`); the
/// document's formatting becomes style runs where it differs from the body's
/// (`DOCXRenderer`), and notes follow the first chapter that refers to them. Pictures stay
/// in the archive until `resource(named:)` reads one, named by their archive entry
/// (`word/media/image1.png`).
///
/// An old binary Word file (`.doc`, an OLE compound file) is `.unsupportedFormat`; a
/// password-protected document, which Office saves as an encrypted compound file, is
/// `.passwordProtected`.
public final class DOCXBook: BookSource {
    public let metadata: BookMetadata
    public let toc: [TOCEntry]
    private let chapters: [ChapterContent]
    private let archive: EPUBArchive

    public var chapterCount: Int { chapters.count }

    /// - Throws: `BookImportError.unreadable`, `.unsupportedFormat` (no Word document, or an
    ///   old `.doc`), `.passwordProtected` (an encrypted document), `.tooLarge` (a main
    ///   document that inflates past `DOCXPackage.maxPartBytes`), `.malformed` (a broken
    ///   document), or `.noText` (one with no text).
    public init(url: URL) throws {
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw BookImportError.unreadable }
        let head: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            head = try handle.read(upToCount: CompoundFile.signature.count) ?? Data()
        } catch {
            throw BookImportError.unreadable
        }
        if CompoundFile.isCompoundFile(head: head) {
            throw CompoundFile.holdsEncryptedPackage(url) ? BookImportError.passwordProtected : BookImportError.unsupportedFormat
        }

        let archive = try EPUBArchive(url: url)
        let package = try DOCXPackage(archive: archive)
        // A whole document over the part cap is too large, not damaged.
        if let size = archive.declaredSize(of: package.mainPart), size > UInt64(DOCXPackage.maxPartBytes) {
            throw BookImportError.tooLarge(limitBytes: DOCXPackage.maxPartBytes)
        }
        guard let document = package.root(of: package.mainPart)?.root, document.name == "document" else {
            throw BookImportError.malformed("unparseable main document: \(package.mainPart)")
        }
        guard let body = document.child(named: "body") else { throw BookImportError.malformed("no body") }

        let stylesPart = package.mainPart(ofType: "styles")
            ?? archive.canonicalName(for: EPUBArchive.join("styles.xml", relativeTo: package.mainPart))
        let styles = DOCXStyles(root: package.root(of: stylesPart)?.root)
        let numbering = DOCXNumbering(root: package.root(of: package.mainPart(ofType: "numbering"))?.root)

        var reader = DOCXReader(
            styles: styles, numbering: numbering, pictures: DOCXReader.pictures(in: package.mainRelationships))
        reader.read(body)
        let blocks = reader.blocks
        var notes: [DOCXNoteKey: [DOCXBlock]] = [:]
        for (type, element) in [("footnotes", "footnote"), ("endnotes", "endnote")] {
            guard let part = package.mainPart(ofType: type), let root = package.root(of: part)?.root else { continue }
            let pictures = DOCXReader.pictures(in: DOCXPackage.relationships(of: part, in: archive))
            for note in root.children(named: element) {
                // Separators and continuation notices are Word's own furniture.
                let noteType = note.wordAttribute("type")?.lowercased() ?? "normal"
                guard noteType == "normal", let id = note.wordAttribute("id") else { continue }
                let key: DOCXNoteKey = element == "footnote" ? .footnote(id) : .endnote(id)
                guard notes[key] == nil else { continue }
                var noteReader = DOCXReader(styles: styles, numbering: numbering, pictures: pictures)
                noteReader.read(note)
                notes[key] = noteReader.blocks
            }
        }

        let plan = DOCXChapterPlanner.plan(blocks)
        var renderer = DOCXRenderer(blocks: blocks, notes: notes)
        var chapters: [ChapterContent] = []
        var toc: [TOCEntry] = []
        for chapter in plan.chapters {
            guard let rendered = renderer.render(chapter, headingLevels: plan.headingLevels) else { continue }
            for (entry, offset) in zip(chapter.entries, rendered.entryOffsets) {
                toc.append(TOCEntry(title: entry.title, level: entry.level, chapterIndex: chapters.count, utf16Offset: offset))
            }
            chapters.append(rendered.content)
        }
        guard !chapters.isEmpty else { throw BookImportError.noText }

        let core = package.coreProperties()
        let titleParagraph = blocks.first { $0.format.heading == .title }
            .map { TextNormalizer.normalizeLine($0.plainText) }.flatMap { $0.isEmpty ? nil : $0 }
        metadata = BookMetadata(
            title: core.title ?? titleParagraph ?? url.deletingPathExtension().lastPathComponent,
            author: core.creator,
            language: core.language,
            identifier: core.identifier)
        self.chapters = chapters
        self.toc = toc
        self.archive = archive
    }

    /// Whether these first bytes are an OLE compound file: an old binary `.doc`, or an
    /// encrypted Office document. `init(url:)` refuses both with the right error, so a file
    /// that starts so can be handed to it.
    public static func isCompoundFile(head: Data) -> Bool {
        CompoundFile.isCompoundFile(head: head)
    }

    /// Whether a ZIP archive is a Word document: its `[Content_Types].xml` lists a Word main
    /// document part (or the package's `officeDocument` relationship names Word's
    /// `word/document.xml`, or that part exists). Spreadsheets and presentations are not.
    public static func matches(archive: EPUBArchive) -> Bool {
        DOCXPackage.mainDocumentPart(in: archive) != nil
    }

    public func chapter(at index: Int) throws -> ChapterContent {
        guard chapters.indices.contains(index) else { throw BookImportError.chapterOutOfRange(index) }
        return chapters[index]
    }

    /// A picture by its archive entry name, as `ChapterContent.Attachment.resourceName` has it.
    public func resource(named name: String) throws -> Data {
        try archive.data(named: name, limit: EPUBArchive.maxResourceSize)
    }
}
