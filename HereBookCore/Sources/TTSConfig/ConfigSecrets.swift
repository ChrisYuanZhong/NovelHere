import Foundation

/// The secrets of one cloud config: its subscription key. The value of the config's
/// Keychain item (`SecretStore`), encoded as JSON; it must never be stored anywhere else.
///
/// The item's format is shared by every build, earlier and later ones reading what this one
/// writes (the shared simulator, a rollback) and this one reading what they wrote:
/// `"primary"`, the key, present when there is one, and `"others"`, always present. Earlier
/// builds kept other secrets of an imported file there and require the member; this build
/// writes it empty and reads only the key (decision 87).
public struct ConfigSecrets: Sendable, Equatable, Codable {
    /// The subscription key of an Azure config.
    public var primary: String?

    public init(primary: String? = nil) {
        self.primary = primary
    }

    private enum CodingKeys: String, CodingKey {
        case primary
        case others
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        primary = try container.decodeIfPresent(String.self, forKey: .primary)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(primary, forKey: .primary)
        try container.encode([JSONValue](), forKey: .others)
    }
}

// The key must never reach a log through print, string interpolation or dump.
extension ConfigSecrets: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "ConfigSecrets(primary: \(primary == nil ? "none" : "<redacted>"))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["primary": primary == nil ? "none" : "<redacted>"], displayStyle: .struct)
    }
}
