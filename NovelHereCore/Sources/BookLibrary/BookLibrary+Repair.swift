import Foundation
import ListeningContracts

// Launch repair of what a killed import or re-import left under `importing/`
// (`removeOrphanedDirectories`).

extension BookLibrary {
    /// Empties `importing/` and removes it. A book's directory set aside by a re-import
    /// (`commitReplacement`) is put back first when the process died before the rows were
    /// replaced: then `<bookID>/` is missing or holds the new files, which the old rows do
    /// not describe, while the set-aside directory does. After the rows were replaced the
    /// new directory matches them and the set-aside one is removed. A set-aside directory
    /// whose book rows cannot be read, or that cannot be moved back, is kept (with
    /// `importing/`) for the next launch: it may be the only copy of the book's files.
    /// Returns how many staged directories were removed.
    func repairInterruptedReplacements(of bookIDs: Set<String>) -> Int {
        var removed = 0
        var keptAny = false
        for name in LibraryFiles.subdirectories(of: layout.stagingRoot) {
            let staged = layout.stagingRoot.appendingPathComponent(name)
            if name.hasSuffix(BookFiles.setAsideSuffix) {
                let bookID = String(name.dropLast(BookFiles.setAsideSuffix.count))
                if bookIDs.contains(bookID) {
                    switch restoreIfDescribed(staged, bookID: bookID) {
                    case .restored:
                        continue
                    case .undecided:
                        keptAny = true
                        continue
                    case .notDescribed:
                        break
                    }
                }
            }
            LibraryFiles.remove(staged)
            removed += 1
        }
        if !keptAny { LibraryFiles.remove(layout.stagingRoot) }
        return removed
    }

    private enum Restoration {
        case restored
        /// The book's directory matches its rows, or the set-aside one does not: it is spare.
        case notDescribed
        /// The rows could not be read, or the move back failed: it is not known to be spare.
        case undecided
    }

    /// Moves a set-aside directory back to `<bookID>/` when it, and not the directory
    /// there, holds what the book's rows describe. The directory there is moved aside first
    /// and removed only once the move back succeeded (put back when it failed).
    private func restoreIfDescribed(_ setAside: URL, bookID: String) -> Restoration {
        let found: BookRecord?
        let chapters: [ChapterRecord]
        do {
            found = try catalog.book(id: bookID)
            chapters = try catalog.chapters(bookID: bookID)
        } catch {
            return .undecided
        }
        guard let book = found else { return .notDescribed }
        let current = layout.directory(ofBook: bookID)
        guard !Self.directory(current, holds: book, chapters: chapters),
              Self.directory(setAside, holds: book, chapters: chapters)
        else { return .notDescribed }
        var displaced: URL?
        if FileManager.default.fileExists(atPath: current.path) {
            let aside = layout.stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
            guard (try? LibraryFiles.move(current, to: aside)) != nil else { return .undecided }
            displaced = aside
        }
        guard (try? LibraryFiles.move(setAside, to: current)) != nil else {
            if let displaced { try? LibraryFiles.move(displaced, to: current) }
            return .undecided
        }
        LibraryFiles.syncDirectory(root)
        if let displaced { LibraryFiles.remove(displaced) }
        return .restored
    }

    /// True when the directory holds the rows' source file and a text file with exactly
    /// every chapter's bytes.
    static func directory(_ directory: URL, holds book: BookRecord, chapters: [ChapterRecord]) -> Bool {
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(book.sourceFileName).path),
              let text = try? Data(contentsOf: BookFiles.textFile(in: directory), options: .alwaysMapped),
              text.count == chapters.last?.textByteRange.upperBound ?? 0
        else { return false }
        return chapters.allSatisfy { $0.content(inTextFile: text) != nil }
    }
}
