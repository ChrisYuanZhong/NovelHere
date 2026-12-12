import CoreText
import Foundation
import Synchronization
import Testing
@testable import ReaderFonts

/// Imported fonts (PLAN 4.5, 11 Application Support/Fonts): copied, checked by CoreText,
/// registered for the process, listed and removed. The font files are the Mac's own, copied
/// into a temporary directory at test time; nothing of them is in the repository.
///
/// Serialized: every test registers fonts in this one process.
@Suite(.serialized) struct FontLibraryTests {
    /// One face (TrueType).
    static let single = URL(fileURLWithPath: "/System/Library/Fonts/Geneva.ttf")
    /// A collection of four faces.
    static let collection = URL(fileURLWithPath: "/System/Library/Fonts/Menlo.ttc")

    /// A root and a folder of picked files of its own, removed with the value.
    final class Place {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nh-fonts-\(UUID().uuidString)")
        var root: URL { directory.appendingPathComponent("Fonts") }
        var picked: URL { directory.appendingPathComponent("Picked") }

        init() throws {
            try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: true)
        }

        /// A copy of `font` as the user would pick it.
        func pick(_ font: URL, as name: String? = nil) throws -> URL {
            let copy = picked.appendingPathComponent(name ?? font.lastPathComponent)
            try FileManager.default.copyItem(at: font, to: copy)
            return copy
        }

        func filesInRoot() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted()
        }

        /// The files under the root CoreText lists among the fonts this process can use.
        func registeredFiles() -> Set<String> {
            let all = CTFontCollectionCreateMatchingFontDescriptors(CTFontCollectionCreateFromAvailableFonts(nil))
            let urls = (all as? [CTFontDescriptor] ?? []).compactMap {
                CTFontDescriptorCopyAttribute($0, kCTFontURLAttribute) as? URL
            }
            let rootPath = root.resolvingSymlinksInPath().path
            return Set(urls.filter { $0.deletingLastPathComponent().resolvingSymlinksInPath().path == rootPath }
                .map(\.lastPathComponent))
        }

        deinit {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @Test func aFontIsCopiedCheckedAndRegistered() async throws {
        let place = try Place()
        let library = FontLibrary(root: place.root)
        let faces = try await library.importFont(from: try place.pick(Self.single))
        #expect(faces.map(\.postScriptName) == ["Geneva"])
        #expect(faces.first?.familyName == "Geneva")
        let file = try #require(faces.first?.fileName)
        #expect(file.hasSuffix(".ttf"))
        #expect(place.filesInRoot() == [file])
        #expect(place.registeredFiles() == [file])
        #expect(await library.fonts() == faces)
        // The picked file is the user's: it stays where it was.
        #expect(FileManager.default.fileExists(atPath: place.picked.appendingPathComponent("Geneva.ttf").path))
        try await library.remove(faces[0])
    }

    @Test func aCollectionGivesEveryFace() async throws {
        let place = try Place()
        let library = FontLibrary(root: place.root)
        let faces = try await library.importFont(from: try place.pick(Self.collection))
        #expect(Set(faces.map(\.postScriptName)) == ["Menlo-Regular", "Menlo-Bold", "Menlo-Italic", "Menlo-BoldItalic"])
        #expect(Set(faces.map(\.fileName)).count == 1)
        #expect(await library.fonts().count == 4)
        // Removing one face removes the file, and every face in it.
        let removed = try await library.remove(faces[2])
        #expect(Set(removed) == Set(faces))
        #expect(await library.fonts().isEmpty)
        #expect(place.filesInRoot().isEmpty)
        #expect(place.registeredFiles().isEmpty)
    }

    @Test func theSameFontTwiceIsADuplicate() async throws {
        let place = try Place()
        let library = FontLibrary(root: place.root)
        let faces = try await library.importFont(from: try place.pick(Self.single))
        let again = try place.pick(Self.single, as: "Geneva copy.TTF")
        await #expect(throws: FontImportFailure.duplicate(postScriptName: "Geneva")) {
            try await library.importFont(from: again)
        }
        #expect(place.filesInRoot() == faces.map(\.fileName))
        try await library.remove(faces[0])
    }

    @Test func aFileThatIsNoFontIsRefusedAndLeavesNothing() async throws {
        let place = try Place()
        let library = FontLibrary(root: place.root)
        let text = place.picked.appendingPathComponent("not a font.ttf")
        try Data("这不是字体。".utf8).write(to: text)
        await #expect(throws: FontImportFailure.notAFont) { try await library.importFont(from: text) }
        let picture = place.picked.appendingPathComponent("cover.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: picture)
        await #expect(throws: FontImportFailure.notAFont) { try await library.importFont(from: picture) }
        #expect(place.filesInRoot().isEmpty)
        #expect(await library.fonts().isEmpty)
    }

    @Test func aFileThatCannotBeReadIsUnreadable() async throws {
        let place = try Place()
        let library = FontLibrary(root: place.root)
        await #expect(throws: FontImportFailure.unreadableFile) {
            try await library.importFont(from: place.picked.appendingPathComponent("gone.otf"))
        }
        #expect(place.filesInRoot().isEmpty)
    }

    /// The next launch: a new library over the same root registers what is there.
    @Test func theFontsOfAnEarlierLaunchAreRegisteredAgain() async throws {
        let place = try Place()
        let first = FontLibrary(root: place.root)
        let faces = try await first.importFont(from: try place.pick(Self.single))
        // What the end of the process does to a process-scope registration.
        _ = await FontRegistration.unregister([place.root.appendingPathComponent(faces[0].fileName)])
        #expect(place.registeredFiles().isEmpty)

        let next = FontLibrary(root: place.root)
        await next.registerAll()
        #expect(await next.fonts() == faces)
        #expect(place.registeredFiles() == Set(faces.map(\.fileName)))
        // Running it again changes nothing.
        await next.registerAll()
        #expect(await next.fonts() == faces)
        try await next.remove(faces[0])
        #expect(place.registeredFiles().isEmpty)
    }

    /// A file half-copied by an import that was killed is neither listed nor registered.
    /// The copy an import makes before checking it, left by an import the system killed:
    /// never listed or registered, and removed at the next launch's registration, as Fonts
    /// is backed up (PLAN 11) and a Chinese font is tens of megabytes. Other hidden files
    /// stay.
    @Test func aStagedFileOfAKilledImportIsRemovedAtLaunch() async throws {
        let place = try Place()
        try FileManager.default.createDirectory(at: place.root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.single, to: place.root.appendingPathComponent(".importing-x.ttf"))
        try Data().write(to: place.root.appendingPathComponent(".DS_Store"))
        let library = FontLibrary(root: place.root)
        await library.registerAll()
        #expect(place.registeredFiles().isEmpty)
        #expect(place.filesInRoot() == [".DS_Store"])
        #expect(await library.fonts().isEmpty)
    }

    /// A file CoreText refuses at launch stays for the next launch but is not listed: a
    /// listed face must be found by its name, or picking it would give the system font.
    @Test func aFileCoreTextRefusesIsNotListed() async throws {
        let place = try Place()
        try FileManager.default.createDirectory(at: place.root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.single, to: place.root.appendingPathComponent("refused.ttf"))
        try FileManager.default.copyItem(at: Self.collection, to: place.root.appendingPathComponent("taken.ttc"))
        let library = FontLibrary(root: place.root, registrar: FontRegistrar(
            register: { urls in Set(urls.filter { $0.lastPathComponent == "refused.ttf" }) },
            unregister: { _ in [] }))
        await library.registerAll()
        #expect(Set(await library.fonts().map(\.fileName)) == ["taken.ttc"])
        #expect(place.filesInRoot() == ["refused.ttf", "taken.ttc"])
    }

    /// Importing a font whose stored copy CoreText refused at launch (unlisted, so it cannot
    /// be removed) tries that copy once more: registered now, it is listed and the import is
    /// a duplicate; refused again, it gives way to the new copy.
    @Test func aRefusedStoredCopyDoesNotBlockImportingTheFontAgain() async throws {
        for refusesAgain in [false, true] {
            let place = try Place()
            try FileManager.default.createDirectory(at: place.root, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: Self.single, to: place.root.appendingPathComponent("refused.ttf"))
            let calls = CallCounter()
            let library = FontLibrary(root: place.root, registrar: FontRegistrar(
                register: { urls in
                    let call = calls.next()
                    let refusing = call == 0 || refusesAgain && call == 1
                    return refusing ? Set(urls.filter { $0.lastPathComponent == "refused.ttf" }) : []
                },
                unregister: { _ in [] }))
            await library.registerAll()
            #expect(await library.fonts().isEmpty)
            let picked = try place.pick(Self.single)
            if refusesAgain {
                let faces = try await library.importFont(from: picked)
                #expect(place.filesInRoot() == faces.map(\.fileName))
                #expect(await library.fonts() == faces)
            } else {
                await #expect(throws: FontImportFailure.duplicate(postScriptName: "Geneva")) {
                    try await library.importFont(from: picked)
                }
                #expect(await library.fonts().map(\.fileName) == ["refused.ttf"])
                #expect(place.filesInRoot() == ["refused.ttf"])
            }
        }
    }

    /// Two imports of one font at once (the actor runs the second while the first waits
    /// for CoreText): one is imported, the other is a duplicate of it.
    @Test func twoImportsOfOneFontAtOnceAddItOnce() async throws {
        let place = try Place()
        let gate = RegistrationGate()
        let library = FontLibrary(root: place.root, registrar: FontRegistrar(
            register: { _ in
                await gate.pass()
                return []
            },
            unregister: { _ in [] }))
        let picked = try place.pick(Self.single)
        let again = try place.pick(Self.single, as: "Geneva again.ttf")
        let first = Task { try await library.importFont(from: picked) }
        await gate.firstArrival()
        await #expect(throws: FontImportFailure.duplicate(postScriptName: "Geneva")) {
            try await library.importFont(from: again)
        }
        await gate.open()
        let faces = try await first.value
        #expect(place.filesInRoot() == faces.map(\.fileName))
        #expect(await library.fonts() == faces)
    }

    /// A registration that fails takes the import back: nothing stays, nothing is listed,
    /// and another try is not taken for a duplicate.
    @Test func anImportCoreTextRefusesLeavesNothing() async throws {
        let place = try Place()
        let library = FontLibrary(root: place.root, registrar: FontRegistrar(
            register: { urls in Set(urls) }, unregister: { _ in [] }))
        await #expect(throws: FontImportFailure.registrationFailed) {
            try await library.importFont(from: try place.pick(Self.single))
        }
        #expect(place.filesInRoot().isEmpty)
        #expect(await library.fonts().isEmpty)
        await #expect(throws: FontImportFailure.registrationFailed) {
            try await library.importFont(from: try place.pick(Self.single, as: "Geneva again.ttf"))
        }
    }

    @Test func removingAFontThatIsGoneRemovesNothing() async throws {
        let place = try Place()
        let library = FontLibrary(root: place.root)
        let ghost = ImportedFont(postScriptName: "Ghost", familyName: "Ghost", displayName: "Ghost", fileName: "ghost.ttf")
        #expect(try await library.remove(ghost).isEmpty)
    }
}

/// Holds the first registration until `open()`, so that another import runs meanwhile;
/// later registrations pass at once.
/// Counts calls from any thread: `next()` answers 0, 1, 2 ...
final class CallCounter: Sendable {
    private let count = Mutex(0)

    func next() -> Int {
        count.withLock { count in
            defer { count += 1 }
            return count
        }
    }
}

actor RegistrationGate {
    private var held: CheckedContinuation<Void, Never>?
    private var arrival: CheckedContinuation<Void, Never>?
    private var hasArrived = false
    private var isOpen = false

    func pass() async {
        guard !hasArrived, !isOpen else { return }
        hasArrived = true
        arrival?.resume()
        arrival = nil
        await withCheckedContinuation { held = $0 }
    }

    /// Returns once the first registration is held.
    func firstArrival() async {
        guard !hasArrived else { return }
        await withCheckedContinuation { arrival = $0 }
    }

    func open() {
        isOpen = true
        held?.resume()
        held = nil
    }
}
