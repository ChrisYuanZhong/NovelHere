import Foundation

/// A JSON document held as a value, so configs can be stored and re-emitted with unknown
/// fields intact. Integers and fractions are kept apart so 64-bit integers survive unchanged;
/// they still compare equal when they are the same number.
public enum JSONValue: Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

public enum JSONParseError: Error, Equatable, Sendable {
    case invalidJSON
}

extension JSONValue: Equatable {
    public static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): true
        case let (.bool(a), .bool(b)): a == b
        case let (.int(a), .int(b)): a == b
        case let (.double(a), .double(b)): a == b
        case let (.int(a), .double(b)), let (.double(b), .int(a)): Int64(exactly: b) == a
        case let (.string(a), .string(b)): a == b
        case let (.array(a), .array(b)): a == b
        case let (.object(a), .object(b)): a == b
        default: false
        }
    }
}

extension JSONValue: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if decoder.codingPath.count >= Self.maxNestingDepth {
            // A container. Decoding recurses once per nesting level; the limit keeps hostile
            // input from exhausting a small (512 KB) thread stack.
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "nested too deeply"))
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .int(value): try container.encode(value)
        case let .double(value):
            if value.isFinite { try container.encode(value) } else { try container.encodeNil() }
        case let .string(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }
}

// MARK: - Parsing and serialising

extension JSONValue {
    /// Containers nested deeper than this are refused (real configs stay under 10).
    public static let maxNestingDepth = 32
    /// Larger input is refused unread.
    public static let maxInputBytes = 8 * 1024 * 1024

    /// Parses JSON text. Tolerates a byte-order mark, UTF-16 input and, as a second attempt,
    /// JSON5 leniencies (trailing commas, comments, single quotes) that hand-edited files have.
    /// Input over `maxInputBytes` or nested beyond `maxNestingDepth` is invalid.
    public static func parse(_ data: Data) throws(JSONParseError) -> JSONValue {
        guard data.count <= maxInputBytes else { throw .invalidJSON }
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            bytes = Data(bytes.dropFirst(3))
        } else if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) {
            guard let text = String(data: bytes, encoding: .utf16) else { throw .invalidJSON }
            bytes = Data(text.utf8)
        }
        let decoder = JSONDecoder()
        if let value = try? decoder.decode(JSONValue.self, from: bytes) { return value }
        decoder.allowsJSON5 = true
        if let value = try? decoder.decode(JSONValue.self, from: bytes) { return value }
        throw .invalidJSON
    }

    /// Deterministic UTF-8 JSON: keys sorted, slashes not escaped, non-finite numbers as null.
    public func serialized(pretty: Bool = false) -> Data {
        var out = ""
        write(to: &out, pretty: pretty, depth: 0)
        return Data(out.utf8)
    }

    private func write(to out: inout String, pretty: Bool, depth: Int) {
        func newline(_ depth: Int) {
            guard pretty else { return }
            out += "\n" + String(repeating: "  ", count: depth)
        }
        switch self {
        case .null: out += "null"
        case let .bool(value): out += value ? "true" : "false"
        case let .int(value): out += String(value)
        case let .double(value): out += value.isFinite ? "\(value)" : "null"
        case let .string(value): Self.writeString(value, to: &out)
        case let .array(items):
            guard !items.isEmpty else { out += "[]"; return }
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += "," }
                newline(depth + 1)
                item.write(to: &out, pretty: pretty, depth: depth + 1)
            }
            newline(depth)
            out += "]"
        case let .object(members):
            guard !members.isEmpty else { out += "{}"; return }
            out += "{"
            for (index, key) in members.keys.sorted().enumerated() {
                if index > 0 { out += "," }
                newline(depth + 1)
                Self.writeString(key, to: &out)
                out += pretty ? ": " : ":"
                members[key]?.write(to: &out, pretty: pretty, depth: depth + 1)
            }
            newline(depth)
            out += "}"
        }
    }

    private static func writeString(_ string: String, to out: inout String) {
        out += "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20:
                let hex = String(scalar.value, radix: 16)
                out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
            default: out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
    }
}

// MARK: - Access

extension JSONValue {
    public var stringValue: String? {
        if case let .string(value) = self { value } else { nil }
    }

    public var arrayValue: [JSONValue]? {
        if case let .array(value) = self { value } else { nil }
    }

    public var objectValue: [String: JSONValue]? {
        if case let .object(value) = self { value } else { nil }
    }

    public subscript(key: String) -> JSONValue? {
        objectValue?[key]
    }

    /// A scalar as text: exported files write numbers as strings and strings as numbers.
    public var looseString: String? {
        switch self {
        case let .string(value): value
        case let .int(value): String(value)
        case let .double(value): Int64(exactly: value).map { String($0) } ?? "\(value)"
        case let .bool(value): value ? "true" : "false"
        case .null, .array, .object: nil
        }
    }

    /// A scalar as a number; nil for empty or non-numeric text.
    public var looseDouble: Double? {
        switch self {
        case let .int(value): Double(value)
        case let .double(value): value.isFinite ? value : nil
        case let .bool(value): value ? 1 : 0
        case let .string(value):
            Double(value.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isFinite ? $0 : nil }
        case .null, .array, .object: nil
        }
    }

    public var looseInt: Int? {
        if case let .int(value) = self { return Int(exactly: value) }
        guard let value = looseDouble else { return nil }
        return Int(exactly: value.rounded(.towardZero))
    }

    /// 1 / "1" / true / "true" / "yes" count as set; everything else (including "") as unset.
    public var looseBool: Bool {
        switch self {
        case let .bool(value): return value
        case let .string(value):
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if text == "true" || text == "yes" { return true }
            return (Double(text) ?? 0) != 0
        case .int, .double: return (looseDouble ?? 0) != 0
        case .null, .array, .object: return false
        }
    }
}

// MARK: - Paths (module-internal editing helper)

enum JSONPathKey: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, Sendable {
    case key(String)
    case index(Int)

    init(stringLiteral value: String) { self = .key(value) }
    init(integerLiteral value: Int) { self = .index(value) }
}

extension JSONValue {
    subscript(path path: [JSONPathKey]) -> JSONValue? {
        var current = self
        for step in path {
            switch (step, current) {
            case let (.key(key), .object(members)):
                guard let next = members[key] else { return nil }
                current = next
            case let (.index(index), .array(items)):
                guard items.indices.contains(index) else { return nil }
                current = items[index]
            default: return nil
            }
        }
        return current
    }

    /// Sets (or with nil removes) the value at `path`. Missing objects on the way are created;
    /// a path through a missing array index or a non-container is ignored.
    mutating func set(_ newValue: JSONValue?, at path: [JSONPathKey]) {
        set(newValue, at: path[...])
    }

    private mutating func set(_ newValue: JSONValue?, at path: ArraySlice<JSONPathKey>) {
        guard let step = path.first else {
            if let newValue { self = newValue }
            return
        }
        let rest = path.dropFirst()
        switch step {
        case let .key(key):
            var members: [String: JSONValue]
            switch self {
            case let .object(existing): members = existing
            case .null: members = [:]
            default: return
            }
            if rest.isEmpty {
                members[key] = newValue
            } else {
                var child = members[key] ?? .null
                child.set(newValue, at: rest)
                if case .null = child, members[key] == nil { return }
                members[key] = child
            }
            self = .object(members)
        case let .index(index):
            guard case var .array(items) = self, items.indices.contains(index) else { return }
            if rest.isEmpty {
                if let newValue { items[index] = newValue } else { items.remove(at: index) }
            } else {
                items[index].set(newValue, at: rest)
            }
            self = .array(items)
        }
    }
}

// MARK: - Literals

extension JSONValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByStringLiteral, ExpressibleByArrayLiteral,
    ExpressibleByDictionaryLiteral {
    public init(nilLiteral: ()) { self = .null }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int64) { self = .int(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}
