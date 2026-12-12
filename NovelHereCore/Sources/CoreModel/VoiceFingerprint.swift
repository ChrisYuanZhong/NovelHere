import Foundation

/// Identifies how stored audio was voiced (PLAN 5.5). It deliberately has no key, region or
/// host, so rotating a key or moving regions keeps all audio.
///
/// Equality is "the same voice" of requests-6 decision 52: two configs are the same voice
/// when their fingerprints match, so the same service family, voice name,
/// style/role/degree/speaking language (folded into `style`), pitch, output format and
/// speed. The key, region, host and config name never count, so two configs with one voice
/// and one speed share stored audio and downloads, across a manual switch and a quota
/// failover alike.
public struct VoiceFingerprint: Hashable, Codable, Sendable, CustomStringConvertible {
    /// e.g. "azure", "system".
    public let serviceFamily: String
    public let voice: String
    public let style: String?
    public let pitch: String?
    public let outputFormat: String
    /// Only when the speaking rate is baked into the audio by the server.
    public let serverRate: String?

    /// Values are trimmed; an empty optional counts as absent.
    public init(
        serviceFamily: String,
        voice: String,
        style: String? = nil,
        pitch: String? = nil,
        outputFormat: String,
        serverRate: String? = nil
    ) {
        self.serviceFamily = Self.trimmed(serviceFamily)
        self.voice = Self.trimmed(voice)
        self.style = Self.optional(style)
        self.pitch = Self.optional(pitch)
        self.outputFormat = Self.trimmed(outputFormat)
        self.serverRate = Self.optional(serverRate)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            serviceFamily: try container.decode(String.self, forKey: .serviceFamily),
            voice: try container.decode(String.self, forKey: .voice),
            style: try container.decodeIfPresent(String.self, forKey: .style),
            pitch: try container.decodeIfPresent(String.self, forKey: .pitch),
            outputFormat: try container.decode(String.self, forKey: .outputFormat),
            serverRate: try container.decodeIfPresent(String.self, forKey: .serverRate)
        )
    }

    /// Canonical text form, e.g.
    /// `family=azure;voice=zh-CN-XiaoxiaoNeural;style=chat;format=audio-24khz-48kbitrate-mono-mp3`.
    /// Absent fields are left out; other bytes than `A-Z a-z 0-9 - . _ ~ +` are percent-encoded.
    /// Stored audio is keyed by this: the format must never change.
    public var stableString: String {
        let fields: [(String, String?)] = [
            ("family", serviceFamily),
            ("voice", voice),
            ("style", style),
            ("pitch", pitch),
            ("format", outputFormat),
            ("rate", serverRate),
        ]
        return fields
            .compactMap { name, value in value.map { "\(name)=\(Self.escaped($0))" } }
            .joined(separator: ";")
    }

    /// First 32 hex digits of the SHA-256 of `stableString`; safe as a file or column name.
    public var stableHash: String {
        String(StableHash.sha256Hex(stableString).prefix(32))
    }

    public var description: String { stableString }

    /// The same voice with no server rate: the key for "audio of this voice" at every speed
    /// (design-2 §1.8). Lookups that decide what plays or counts as covered keep the rate;
    /// removing or measuring a voice's audio, and the usage meter's key, leave it out.
    public var ignoringRate: VoiceFingerprint {
        VoiceFingerprint(
            serviceFamily: serviceFamily, voice: voice, style: style, pitch: pitch, outputFormat: outputFormat)
    }

    /// True when the two differ at most in their speed (`serverRate`).
    public func isSameVoice(as other: VoiceFingerprint) -> Bool {
        ignoringRate == other.ignoringRate
    }

    private static func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func optional(_ value: String?) -> String? {
        guard let value = value.map(trimmed), !value.isEmpty else { return nil }
        return value
    }

    private static func escaped(_ value: String) -> String {
        let hex = Array("0123456789ABCDEF".utf8)
        var bytes: [UInt8] = []
        for byte in value.utf8 {
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "~"), UInt8(ascii: "+"):
                bytes.append(byte)
            default:
                bytes.append(UInt8(ascii: "%"))
                bytes.append(hex[Int(byte >> 4)])
                bytes.append(hex[Int(byte & 0x0F)])
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

extension VoiceFingerprint {
    /// The marker an OpenAI-compatible voice's `style` carries when its server doesn't
    /// honor `speed` (decision 96): such a voice is a Fixed Speed voice.
    public static let fixedSpeedMarker = "speed=fixed"

    /// Audio of this voice is always made at 1× (a Fixed Speed voice, design-2 §1.1): an
    /// Azure voice with a ":" in its name (MAI, Dragon), whose requests carry no prosody,
    /// or an OpenAI-compatible voice whose server doesn't take `speed`. The rule the
    /// coordinator and the meters read, which see the fingerprint and not the config.
    public var isFixedSpeed: Bool {
        switch serviceFamily {
        case "azure": voice.contains(":")
        case "openai-compatible": style?.split(separator: "|").contains { $0 == Self.fixedSpeedMarker } ?? false
        default: false
        }
    }
}
