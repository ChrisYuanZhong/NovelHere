import CoreText
import Foundation

/// The fonts the user imported (PLAN 4.5 "imported TTF/OTF", 11 `Application Support/Fonts`):
/// copied into the root, checked with CoreText, registered for this process at launch
/// (`registerAll`) and after each import, listed, and removed again.
///
/// One per process, made by the `Listening` facade with `Application Support/Fonts` as its
/// root. Nothing here is UIKit: the reader finds a registered face by its PostScript name.
///
/// Invariants:
/// - A file is in the root only once CoreText has read at least one face from it and none
///   of its faces is imported already (by PostScript name), counting an import still
///   registering its file; a failed import leaves nothing behind.
/// - Every file in the root is registered once `registerAll` has run, except those CoreText
///   refused; an import registers its file before it returns, and a removal unregisters
///   before it deletes.
/// - Only the faces of registered files are listed: a listed face is found by its name.
public actor FontLibrary {
    /// The file types a font may come in: TrueType and OpenType, single or collection.
    public static let fileExtensions: Set<String> = ["ttf", "otf", "ttc", "otc"]

    let root: URL
    private let registrar: FontRegistrar
    /// Faces by file name, as last read from the root; nil until read.
    private var faces: [String: [ImportedFont]]?
    /// Files registered in this process.
    private var registered: Set<String> = []
    /// Files CoreText is being asked to register by an import.
    private var registering: Set<String> = []

    /// - Parameter root: `Application Support/Fonts`, created when missing (backed up,
    ///   PLAN 11).
    public init(root: URL) {
        self.init(root: root, registrar: .coreText)
    }

    init(root: URL, registrar: FontRegistrar) {
        self.root = root
        self.registrar = registrar
    }

    /// Every imported face that can be used, by family and then display name: those of the
    /// files registered (`registerAll`, `importFont`).
    public func fonts() -> [ImportedFont] {
        Self.sorted(storedFaces().filter { registered.contains($0.key) }.values.flatMap(\.self))
    }

    /// Registers every font file in the root for this process (called once at launch, off
    /// the launch's path). A file CoreText refuses stays, unlisted, and is tried again at
    /// the next launch, or when the same font is imported again (`importFont`: refused once
    /// more, it gives way to the new copy). First the copies of imports that never finished (the app was killed
    /// between copying and moving) are deleted: no import runs yet, as the library is made
    /// at launch and an import waits for this.
    public func registerAll() async {
        removeStagedCopies()
        let files = storedFaces().keys.filter { !registered.contains($0) }.sorted()
        let refused = await registrar.register(files.map(url(of:)))
        for file in files where !refused.contains(url(of: file)) { registered.insert(file) }
    }

    /// Copies a font file into the root and registers it; returns its faces. The picked
    /// file may be outside the app's container (Files): it is read under its security
    /// scope.
    public func importFont(from source: URL) async throws(FontImportFailure) -> [ImportedFont] {
        let fileExtension = source.pathExtension.lowercased()
        guard Self.fileExtensions.contains(fileExtension) else { throw .notAFont }
        let staged = root.appendingPathComponent("\(Self.stagedPrefix)\(UUID().uuidString).\(fileExtension)")
        try copy(source, to: staged)
        let newFaces = ImportedFont.faces(inFileAt: staged)
        guard !newFaces.isEmpty else {
            try? FileManager.default.removeItem(at: staged)
            throw .notAFont
        }
        let names = Set(newFaces.map(\.postScriptName))
        let holders = storedFaces().filter { $0.value.contains { names.contains($0.postScriptName) } }.keys.sorted()
        if !holders.isEmpty {
            let held = Set(holders.flatMap { storedFaces()[$0] ?? [] }.map(\.postScriptName))
            let duplicate = newFaces.first { held.contains($0.postScriptName) }?.postScriptName ?? ""
            // Stored files CoreText refused at launch are not listed, so nothing can remove
            // them: they are tried once more, and when refused again give way to this copy.
            let unusable = holders.allSatisfy { !registered.contains($0) && !registering.contains($0) }
            guard unusable, await !registersAgain(holders) else {
                try? FileManager.default.removeItem(at: staged)
                throw .duplicate(postScriptName: duplicate)
            }
        }
        let fileName = "\(UUID().uuidString).\(fileExtension)"
        let destination = url(of: fileName)
        do {
            try FileManager.default.moveItem(at: staged, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw .unreadableFile
        }
        let imported = newFaces.map { face in
            var face = face
            face.fileName = fileName
            return face
        }
        // Among the stored faces before registering, which suspends: an import of the same
        // font meanwhile is a duplicate of this one. Listed only once registered.
        faces?[fileName] = imported
        registering.insert(fileName)
        let refused = await registrar.register([destination])
        registering.remove(fileName)
        guard refused.isEmpty else {
            faces?[fileName] = nil
            try? FileManager.default.removeItem(at: destination)
            throw .registrationFailed
        }
        registered.insert(fileName)
        return imported
    }

    /// Registers stored files CoreText refused before; true when any of them now registers
    /// (it is listed from then on). Those refused again are deleted. While CoreText is
    /// asked, they count as registering: another import of the font is their duplicate.
    private func registersAgain(_ files: [String]) async -> Bool {
        registering.formUnion(files)
        let refused = await registrar.register(files.map(url(of:)))
        registering.subtract(files)
        var any = false
        for file in files {
            if refused.contains(url(of: file)) {
                try? FileManager.default.removeItem(at: url(of: file))
                faces?[file] = nil
            } else {
                registered.insert(file)
                any = true
            }
        }
        return any
    }

    /// Unregisters the file that holds `font` and deletes it; returns every face that went
    /// with it (a collection's other faces too). Removing a font that is not there removes
    /// nothing.
    @discardableResult
    public func remove(_ font: ImportedFont) async throws(FontImportFailure) -> [ImportedFont] {
        guard let removed = storedFaces()[font.fileName] else { return [] }
        let file = url(of: font.fileName)
        if registered.contains(font.fileName) {
            _ = await registrar.unregister([file])
            registered.remove(font.fileName)
        }
        do {
            try FileManager.default.removeItem(at: file)
        } catch {
            // Still there: registered again so the reader keeps finding it.
            if await registrar.register([file]).isEmpty { registered.insert(font.fileName) }
            throw .removalFailed
        }
        faces?[font.fileName] = nil
        return removed
    }

    // MARK: - Files

    private func url(of fileName: String) -> URL {
        root.appendingPathComponent(fileName)
    }

    /// The name an import's copy has until CoreText has checked it.
    private static let stagedPrefix = ".importing-"

    private func removeStagedCopies() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names where name.hasPrefix(Self.stagedPrefix) {
            try? FileManager.default.removeItem(at: url(of: name))
        }
    }

    /// The faces of every font file in the root, read once; files being imported (hidden)
    /// and files that hold no face are left out.
    private func storedFaces() -> [String: [ImportedFont]] {
        if let faces { return faces }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        var read: [String: [ImportedFont]] = [:]
        for name in names where !name.hasPrefix(".") && Self.fileExtensions.contains((name as NSString).pathExtension.lowercased()) {
            let found = ImportedFont.faces(inFileAt: url(of: name))
            if !found.isEmpty { read[name] = found }
        }
        faces = read
        return read
    }

    private func copy(_ source: URL, to destination: URL) throws(FontImportFailure) {
        let isScoped = source.startAccessingSecurityScopedResource()
        defer { if isScoped { source.stopAccessingSecurityScopedResource() } }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            throw .unreadableFile
        }
    }

    private static func sorted(_ faces: [ImportedFont]) -> [ImportedFont] {
        faces.sorted { ($0.familyName, $0.displayName, $0.postScriptName) < ($1.familyName, $1.displayName, $1.postScriptName) }
    }
}
