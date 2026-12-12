import Foundation

/// The two text encodings a MOBI header names: 65001 (UTF-8) and 1252 (Windows-1252).
/// Everything handed on (strings, the HTML the converter reads) is valid UTF-8: damaged
/// UTF-8 is repaired with U+FFFD, and Windows-1252 is mapped byte by byte.
enum MOBITextEncoding: Sendable, Equatable {
    case utf8
    case windows1252

    init?(code: Int) {
        switch code {
        case 65001: self = .utf8
        case 1252: self = .windows1252
        default: return nil
        }
    }

    func string<Bytes: Collection<UInt8>>(_ bytes: Bytes) -> String {
        switch self {
        case .utf8:
            return String(decoding: bytes, as: UTF8.self)
        case .windows1252:
            var scalars = String.UnicodeScalarView()
            scalars.reserveCapacity(bytes.count)
            for byte in bytes {
                scalars.append(Self.windows1252Scalar(byte))
            }
            return String(scalars)
        }
    }

    /// The bytes as valid UTF-8, for the HTML converter: UTF-8 that is already valid is
    /// passed through as it is (checked by reading it as a string once).
    func utf8Data<Bytes: Collection<UInt8>>(_ bytes: Bytes) -> Data {
        if self == .utf8 {
            let data = Data(bytes)
            if String(data: data, encoding: .utf8) != nil { return data }
        }
        return Data(string(bytes).utf8)
    }

    /// Windows-1252 differs from Latin-1 only in 0x80...0x9F; its five unassigned bytes
    /// keep their Latin-1 (C1 control) values, as browsers read them.
    private static func windows1252Scalar(_ byte: UInt8) -> Unicode.Scalar {
        guard (0x80...0x9F).contains(byte) else { return Unicode.Scalar(byte) }
        let value = windows1252High[Int(byte) - 0x80]
        return Unicode.Scalar(value) ?? Unicode.Scalar(byte)
    }

    private static let windows1252High: [UInt32] = [
        0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
        0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
        0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
        0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178,
    ]
}
