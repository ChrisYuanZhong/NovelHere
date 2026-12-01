import Darwin
import Foundation

/// The file system calls of the library, one function each. Failures that an import must
/// report become `BookImportFailure.fileSystem(code:)` with the `errno` (or the Cocoa code
/// when there is none); removals are best effort, because whatever they leave behind is a
/// directory without a book row, which `BookLibrary.removeOrphanedDirectories()` removes at
/// the next launch.
enum LibraryFiles {
    /// The size of a regular file; `.unreadable` when there is none or it cannot be asked.
    static func size(of url: URL) throws(BookImportFailure) -> Int64 {
        var info = stat()
        guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw .unreadable }
        return Int64(info.st_size)
    }

    static func createDirectory(_ url: URL) throws(BookImportFailure) {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw .fileSystem(code: code(of: error))
        }
    }

    static func copy(_ source: URL, to destination: URL) throws(BookImportFailure) {
        do {
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            throw .fileSystem(code: code(of: error))
        }
    }

    /// A rename: atomic, within the root's volume.
    static func move(_ source: URL, to destination: URL) throws(BookImportFailure) {
        guard Darwin.rename(source.path, destination.path) == 0 else { throw .fileSystem(code: Int(errno)) }
    }

    /// Writes a new file and syncs it.
    static func write(_ data: Data, to url: URL) throws(BookImportFailure) {
        let file = try SyncedFileWriter(creating: url)
        try file.append(data)
        try file.finish()
    }

    /// Flushes a file's data to the device (fsync), so that the rows inserted after it
    /// never point at bytes a system crash could lose.
    static func sync(_ url: URL) throws(BookImportFailure) {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw .fileSystem(code: Int(errno)) }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else { throw .fileSystem(code: Int(errno)) }
    }

    /// Makes a rename in this directory durable. Best effort: the rows decide what is a book.
    static func syncDirectory(_ url: URL) {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        _ = fsync(descriptor)
        close(descriptor)
    }

    /// Removes a file or a directory with everything in it; nothing there is not an error.
    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Names of the directories directly under `url`, sorted; empty when it cannot be listed.
    static func subdirectories(of url: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return names.filter { isDirectory(url.appendingPathComponent($0)) }.sorted()
    }

    /// The POSIX code under a Foundation error, else its own code.
    static func code(of error: any Error) -> Int {
        var current: NSError? = error as NSError
        while let candidate = current {
            if candidate.domain == NSPOSIXErrorDomain { return candidate.code }
            current = candidate.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return (error as NSError).code
    }
}

/// A new file written front to back and synced: `text.utf8` chapter by chapter, and the
/// small files of a book directory (the cover, the source hash).
struct SyncedFileWriter {
    private let handle: FileHandle

    /// Creates the file, which must not exist yet (it is in a new staging directory). A
    /// failure is the `errno` of `open(2)`.
    init(creating url: URL) throws(BookImportFailure) {
        let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { throw .fileSystem(code: Int(errno)) }
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    func append(_ data: Data) throws(BookImportFailure) {
        do {
            try handle.write(contentsOf: data)
        } catch {
            try? handle.close()
            throw .fileSystem(code: LibraryFiles.code(of: error))
        }
    }

    /// Syncs and closes the file.
    func finish() throws(BookImportFailure) {
        do {
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw .fileSystem(code: LibraryFiles.code(of: error))
        }
    }

    /// Closes the file without syncing it: the import stopped and the file is removed.
    func abandon() {
        try? handle.close()
    }
}
