import Foundation

/// A file system call that failed, with its `errno`.
struct FileFailure: Error, Equatable {
    let code: Int32
}

/// What a path names right now, as far as the store needs to know.
enum FileStatus: Equatable {
    /// Nothing is there (`ENOENT`): a fact, unlike `unknown`.
    case missing
    case file(size: Int)
    case directory
    /// A link, a device, anything else the store never creates.
    case other
    /// The question could not be answered (no permission, protected data not yet
    /// available). Nothing is ever removed on the strength of this.
    case unknown
}

/// The file system calls of the store, one function each, reporting `errno`.
///
/// Used by `AudioStore` and `PieceFile`; nothing else in the module touches a file. The
/// calls are POSIX rather than `FileManager` where the store needs the error code or a file
/// descriptor that stays valid across a rename.
struct PosixFiles: Sendable {
    /// A step that changes or reads a file, as tests name it.
    enum Step: Sendable, Hashable {
        case makeDirectory, create, open, write, read, sync, rename, truncate, unlink
    }

    /// Test seam: asked before every step; a returned `errno` makes the step fail with it
    /// and do nothing. This is how tests stop the write path between two steps and how they
    /// produce a full disk. Nil in the app.
    var fault: (@Sendable (Step) -> Int32?)?

    private func check(_ step: Step) throws(FileFailure) {
        if let code = fault?(step) { throw FileFailure(code: code) }
    }

    private static func lastError() -> FileFailure {
        FileFailure(code: errno)
    }

    // MARK: - Directories

    /// Creates the directory and every missing parent.
    func makeDirectories(_ path: String) throws(FileFailure) {
        try check(.makeDirectory)
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        } catch {
            throw FileFailure(code: Self.code(of: error))
        }
    }

    /// Names in a directory; empty when it cannot be listed.
    func entries(of path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted()
    }

    /// Removes a directory only if it is empty.
    func removeIfEmpty(_ path: String) {
        _ = rmdir(path)
    }

    /// Removes a directory with everything in it. A directory that is not there is not an
    /// error.
    func removeTree(_ path: String) throws(FileFailure) {
        try check(.unlink)
        do {
            try FileManager.default.removeItem(atPath: path)
        } catch {
            let code = Self.code(of: error)
            if code != ENOENT { throw FileFailure(code: code) }
        }
    }

    /// Makes a rename in this directory durable. Best effort: the index, not the directory,
    /// decides what is audio.
    func syncDirectory(_ path: String) {
        let descriptor = Darwin.open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        _ = fsync(descriptor)
        close(descriptor)
    }

    // MARK: - Paths

    func status(of path: String) -> FileStatus {
        var info = stat()
        guard lstat(path, &info) == 0 else { return errno == ENOENT ? .missing : .unknown }
        switch info.st_mode & S_IFMT {
        case S_IFREG: return .file(size: Int(info.st_size))
        case S_IFDIR: return .directory
        default: return .other
        }
    }

    func rename(_ source: String, to destination: String) throws(FileFailure) {
        try check(.rename)
        guard Darwin.rename(source, destination) == 0 else { throw Self.lastError() }
    }

    /// Removes a file or a link. A path that names nothing is not an error.
    func unlink(_ path: String) throws(FileFailure) {
        try check(.unlink)
        guard Darwin.unlink(path) == 0 || errno == ENOENT else { throw Self.lastError() }
    }

    // MARK: - Descriptors

    /// A new, empty file for reading and writing; what was there under the name is gone.
    func create(_ path: String) throws(FileFailure) -> Int32 {
        try check(.create)
        let descriptor = Darwin.open(path, O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Self.lastError() }
        return descriptor
    }

    func open(_ path: String, writable: Bool) throws(FileFailure) -> Int32 {
        try check(.open)
        let descriptor = Darwin.open(path, (writable ? O_RDWR : O_RDONLY) | O_CLOEXEC)
        guard descriptor >= 0 else { throw Self.lastError() }
        return descriptor
    }

    func size(of descriptor: Int32) throws(FileFailure) -> Int {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw Self.lastError() }
        return Int(info.st_size)
    }

    /// Writes all of `data` at `offset`, or throws. After a throw some of it may be in the
    /// file.
    func write(_ data: Data, to descriptor: Int32, at offset: Int) throws(FileFailure) {
        try check(.write)
        let failure: FileFailure? = data.withUnsafeBytes { buffer in
            var done = 0
            while done < buffer.count {
                let written = pwrite(descriptor, buffer.baseAddress! + done, buffer.count - done, off_t(offset + done))
                if written > 0 {
                    done += written
                } else if written == 0 {
                    return FileFailure(code: EIO)
                } else if errno != EINTR {
                    return Self.lastError()
                }
            }
            return nil
        }
        if let failure { throw failure }
    }

    /// Up to `count` bytes at `offset`; fewer only at the end of the file.
    func read(_ descriptor: Int32, at offset: Int, count: Int) throws(FileFailure) -> Data {
        try check(.read)
        var data = Data(count: count)
        var failure: FileFailure?
        let filled = data.withUnsafeMutableBytes { buffer in
            while true {
                let result = pread(descriptor, buffer.baseAddress, buffer.count, off_t(offset))
                if result >= 0 { return result }
                if errno != EINTR {
                    failure = Self.lastError()
                    return 0
                }
            }
        }
        if let failure { throw failure }
        data.removeSubrange(filled...)
        return data
    }

    func sync(_ descriptor: Int32) throws(FileFailure) {
        try check(.sync)
        guard fsync(descriptor) == 0 else { throw Self.lastError() }
    }

    func truncate(_ descriptor: Int32, to length: Int) throws(FileFailure) {
        try check(.truncate)
        guard ftruncate(descriptor, off_t(length)) == 0 else { throw Self.lastError() }
    }

    // MARK: - Error codes

    /// The `errno` inside a Foundation error; `EIO` when it carries none.
    private static func code(of error: any Error) -> Int32 {
        var current: NSError? = error as NSError
        while let candidate = current {
            if candidate.domain == NSPOSIXErrorDomain { return Int32(candidate.code) }
            current = candidate.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return EIO
    }
}
