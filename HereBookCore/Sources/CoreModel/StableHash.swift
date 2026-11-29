import CryptoKit
import Foundation

/// Hashes that are identical across launches, devices and OS versions (unlike `Hasher`).
public enum StableHash {
    /// Lowercase hex SHA-256 of the string's UTF-8 bytes (64 characters).
    public static func sha256Hex(_ string: String) -> String {
        sha256Hex(Data(string.utf8))
    }

    public static func sha256Hex(_ data: Data) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var hex: [UInt8] = []
        hex.reserveCapacity(64)
        for byte in SHA256.hash(data: data) {
            hex.append(digits[Int(byte >> 4)])
            hex.append(digits[Int(byte & 0x0F)])
        }
        return String(decoding: hex, as: UTF8.self)
    }
}
