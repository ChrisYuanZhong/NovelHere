import Foundation
import Synchronization
import CoreModel
import ZIPFoundation

/// Read-only view of the EPUB's ZIP container. Entries are read into memory by exact name
/// and never written to disk, so names that no file system would accept are harmless.
/// Public for the other ZIP-based formats (DOCX, zipped FB2), which need the same limits.
public final class EPUBArchive: Sendable {
    /// ZIPFoundation's archive is not thread-safe and not Sendable: it only lives behind the lock.
    private struct State {
        let archive: Archive
        let entries: [String: Entry]
    }

    private let state: Mutex<State>
    /// Exact entry names of all files.
    public let names: Set<String>
    /// Forgiving lookup key -> exact name, for references that differ in case, NFC/NFD or slashes.
    private let foldedNames: [String: String]

    /// Largest container, package, navigation or content document that is inflated. Parsing
    /// a content document takes many times its size in memory, and real ones stay far below
    /// this (a whole long novel in a single file is about 20 MB).
    public static let maxDocumentSize = 32 * 1024 * 1024
    /// Largest image or other resource handed out.
    public static let maxResourceSize = 128 * 1024 * 1024

    private static let legacyNameEncodings = [TextEncodings.gb18030, TextEncodings.big5]

    public init(url: URL) throws {
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw BookImportError.unreadable
        }
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read, pathEncoding: nil)
        } catch {
            throw BookImportError.unsupportedFormat
        }

        var entries: [String: Entry] = [:]
        var folded: [String: String] = [:]
        for entry in archive where entry.type == .file {
            for name in Self.names(of: entry) where !name.isEmpty && entries[name] == nil {
                entries[name] = entry
                let key = Self.fold(name)
                if folded[key] == nil { folded[key] = name }
            }
        }
        names = Set(entries.keys)
        foldedNames = folded
        state = Mutex(State(archive: archive, entries: entries))
    }

    public func contains(_ name: String) -> Bool {
        names.contains(name)
    }

    /// The exact entry name for a path, tolerating case, normalization form and slash differences.
    public func canonicalName(for path: String) -> String? {
        names.contains(path) ? path : foldedNames[Self.fold(path)]
    }

    /// The names an entry can be asked for by. Many books store UTF-8 names without setting
    /// the ZIP UTF-8 flag. Names that are not UTF-8 were written in the packer's code page:
    /// for Chinese books GBK or Big5, which cannot be told apart, so both readings are
    /// registered and the UTF-8 href in the package document picks the right one.
    private static func names(of entry: Entry) -> [String] {
        let utf8Name = entry.path(using: .utf8)
        if !utf8Name.isEmpty { return [utf8Name] }
        var names: [String] = []
        for encoding in legacyNameEncodings {
            let name = entry.path(using: encoding)
            if !name.isEmpty, !names.contains(name) { names.append(name) }
        }
        return names.isEmpty ? [entry.path] : names
    }

    /// The inflated size an entry's header declares; nil for no such entry. A hint for
    /// choosing between entries without inflating them: `data(named:limit:)` does not trust
    /// it, and counts the bytes.
    public func declaredSize(of name: String) -> UInt64? {
        state.withLock { state in state.entries[name]?.uncompressedSize }
    }

    private struct LargerThanDeclared: Error {}

    /// Inflates one entry. The size in the entry's header is not trusted: bytes are counted as
    /// they come out, and an entry that is over `limit`, or longer than it declared, is refused.
    /// - Throws: `BookImportError.tooLarge` for an entry that declares more than `limit`
    ///   (a whole book over a size cap is not damaged); `.malformed` for one that holds more
    ///   than it declared or cannot be inflated; `.resourceNotFound`.
    public func data(named name: String, limit: Int = EPUBArchive.maxDocumentSize) throws -> Data {
        try state.withLock { state in
            guard let entry = state.entries[name] else {
                throw BookImportError.resourceNotFound(name)
            }
            guard entry.uncompressedSize <= UInt64(max(limit, 0)) else {
                throw BookImportError.tooLarge(limitBytes: limit)
            }
            let declared = Int(entry.uncompressedSize)
            var data = Data()
            data.reserveCapacity(min(declared, 1024 * 1024))
            do {
                _ = try state.archive.extract(entry) { chunk in
                    guard data.count + chunk.count <= declared else { throw LargerThanDeclared() }
                    data.append(chunk)
                }
            } catch is LargerThanDeclared {
                throw BookImportError.malformed("entry larger than declared: \(name)")
            } catch {
                throw BookImportError.malformed("cannot read entry: \(name)")
            }
            return data
        }
    }

    public struct Target: Equatable, Sendable {
        public var entryName: String
        public var fragment: String?
    }

    /// Resolves an href found in `base` (an entry name) to an existing entry.
    /// The fragment is split off, the path percent-decoded and "./" and "../" collapsed.
    /// Returns nil for external URLs and for paths that are not in the archive.
    public func resolve(href: String, relativeTo base: String) -> Target? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var path = trimmed[...]
        var fragment: String?
        if let hash = trimmed.firstIndex(of: "#") {
            path = trimmed[..<hash]
            let raw = String(trimmed[trimmed.index(after: hash)...])
            fragment = raw.isEmpty ? nil : (raw.removingPercentEncoding ?? raw)
        }
        if path.isEmpty {
            return contains(base) ? Target(entryName: base, fragment: fragment) : nil
        }

        // Unencoded names may contain ':' or '?', so the archive is asked before anything is
        // ruled out as a URL scheme or a query.
        var candidates = [String(path)]
        if let decoded = path.removingPercentEncoding, decoded != candidates[0] {
            candidates.insert(decoded, at: 0)
        }
        if let query = path.firstIndex(of: "?") {
            let withoutQuery = String(path[..<query])
            candidates.append(withoutQuery.removingPercentEncoding ?? withoutQuery)
        }
        for candidate in candidates {
            if let name = canonicalName(for: Self.join(candidate, relativeTo: base)) {
                return Target(entryName: name, fragment: fragment)
            }
        }
        return nil
    }

    /// Joins a relative path onto the directory of `base`; a leading "/" means the archive root.
    public static func join(_ path: String, relativeTo base: String) -> String {
        var components: [Substring] = []
        if !path.hasPrefix("/") {
            // Some packers write entry names with backslashes (the lookup accepts either).
            components = Array(base.split(whereSeparator: { $0 == "/" || $0 == "\\" }).dropLast())
        }
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".": continue
            case "..": if !components.isEmpty { components.removeLast() }
            default: components.append(component)
            }
        }
        return components.joined(separator: "/")
    }

    private static func fold(_ name: String) -> String {
        var folded = name.replacingOccurrences(of: "\\", with: "/")
        while folded.hasPrefix("./") { folded.removeFirst(2) }
        while folded.hasPrefix("/") { folded.removeFirst() }
        return folded.precomposedStringWithCanonicalMapping.lowercased()
    }
}
