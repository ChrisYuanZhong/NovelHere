import CoreModel
import Foundation

/// The only text a `DiagnosticEvent` can carry: a short machine name (a host, a voice, an
/// error domain) or the 8-digit hash of anything else. PLAN 12: the diagnostics log holds
/// "no book text, no key", and since the log is exportable that is enforced by this type
/// rather than by care at every call site.
///
/// A candidate becomes a label only if it is
/// - 1...64 characters of ASCII letters, digits and `. - _ :` (so no spaces, no
///   punctuation of prose and no character of Chinese text: a sentence does not fit), and
/// - has no run of 20 or more letters and digits with a digit among them (subscription
///   keys, tokens and hashes are such runs).
///
/// Everything else can only go in hashed: `#` and the first 8 hex digits of its SHA-256.
/// That is enough to tell two configs apart in a log and says nothing about the value.
///
/// The test is a shape test and no more: a secret broken by separators (a UUID-shaped key)
/// or a single word of a book passes it. What keeps those out of the log is that the
/// label fields of every payload are set only by the payload's initializer, from a hashed
/// id or a `HostKey` (see `DiagnosticEvent`); a label made elsewhere has no event to go in.
public struct DiagnosticLabel: Sendable, Hashable, CustomStringConvertible {
    public static let maxLength = 64
    /// A run of letters and digits this long that contains a digit is taken for a secret.
    /// A few names have such a run too (the voice "en-US-JennyMultilingualV2Neural"): they go
    /// in hashed, which costs the log its readability there and nothing else.
    public static let keyShapedRunLength = 20

    public let text: String

    /// Nil when `candidate` could be prose or a secret.
    public init?(_ candidate: String) {
        guard Self.isPlainName(candidate) || Self.isHashedForm(candidate) else { return nil }
        text = candidate
    }

    /// `candidate` itself when it qualifies as a name, its hash otherwise. For values that
    /// are names in practice (hosts, voices, error domains) but come from stored configs or
    /// the network.
    public init(orHashOf candidate: String) {
        self = DiagnosticLabel(candidate) ?? .hashed(candidate)
    }

    private init(hashing value: String) {
        text = "#" + StableHash.sha256Hex(value).prefix(8)
    }

    /// For identifiers that must never appear as they are: config ids, book ids, key
    /// fingerprints. The same value always gives the same label.
    public static func hashed(_ value: String) -> DiagnosticLabel {
        DiagnosticLabel(hashing: value)
    }

    public var description: String { text }

    private static func isLetterOrDigit(_ byte: UInt8) -> Bool {
        isDigit(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }

    private static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }

    static func isPlainName(_ candidate: String) -> Bool {
        let bytes = Array(candidate.utf8)
        guard (1...maxLength).contains(bytes.count) else { return false }
        var run = 0
        var runHasDigit = false
        for byte in bytes {
            if isLetterOrDigit(byte) {
                run += 1
                runHasDigit = runHasDigit || isDigit(byte)
                if run >= keyShapedRunLength, runHasDigit { return false }
            } else if [UInt8(ascii: "."), UInt8(ascii: "-"), UInt8(ascii: "_"), UInt8(ascii: ":")].contains(byte) {
                run = 0
                runHasDigit = false
            } else {
                return false
            }
        }
        return true
    }

    /// `#` and 8 lowercase hex digits: what `hashed` produces.
    static func isHashedForm(_ candidate: String) -> Bool {
        let bytes = Array(candidate.utf8)
        guard bytes.count == 9, bytes[0] == UInt8(ascii: "#") else { return false }
        return bytes.dropFirst().allSatisfy { isDigit($0) || (0x61...0x66).contains($0) }
    }
}

extension DiagnosticLabel: Codable {
    /// Decoding goes through the same test as every other way in: text that does not
    /// qualify comes out hashed.
    public init(from decoder: any Decoder) throws {
        self.init(orHashOf: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }
}
