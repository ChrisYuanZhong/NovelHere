import Foundation

/// Why a config cannot be used by the native Azure provider. The app localises these;
/// associated strings are diagnostics, not UI text.
public enum UnsupportedReason: Error, Equatable, Sendable, Codable {
    /// `_ClassName` is not "JxdAdvCustomTTS": probably not a TTS-source file at all.
    case wrongClassName
    /// A required field is missing or has the wrong shape.
    case malformed(String)
    /// More than one request step in `ttsHandles`.
    case multipleSteps
    case loginRequired
    case webView
    /// http://, ws://, wss:// or any scheme other than https.
    case nonHTTPS
    case notAzureHost
    /// An Azure speech host, but not plain `/cognitiveservices/v1` (other path, port or query).
    case notAzureEndpoint
    case notPOST
    /// `parser.playData` is not "ResponseData": the response is not the audio itself.
    case parserNotDirectAudio
    case unrecognisedDynScript
    /// The request body is not an SSML document.
    case notSSML
    /// SSML, but not one `<voice>` around one text slot with only express-as / prosody
    /// (pitch, rate) wrappers; sending it natively would silently change it.
    case unsupportedSSML(String)
    /// A `%@name&` placeholder other than content and voiceName.
    case unknownPlaceholder(String)
    case noTextPlaceholder
}

/// What import removes from a config. Codable so the whole set is one Keychain item; it must
/// never be stored anywhere else.
public struct ConfigSecrets: Sendable, Equatable, Codable {
    /// Stands where `SecretRedaction.placeholder` is: the subscription key of an Azure config.
    public var primary: String?
    /// `others[n - 1]` stands where `SecretRedaction.placeholder(n)` is.
    public var others: [JSONValue]

    public init(primary: String? = nil, others: [JSONValue] = []) {
        self.primary = primary
        self.others = others
    }

    public var isEmpty: Bool { primary == nil && others.isEmpty }
}

extension ConfigSecrets: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "ConfigSecrets(primary: \(primary == nil ? "none" : "<redacted>"), others: \(others.count) <redacted>)"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["primary": primary == nil ? "none" : "<redacted>", "others": others.count], displayStyle: .struct)
    }
}

/// One config from an imported file. Not Codable on purpose: persist `storedJSON` and put
/// `secrets` in the Keychain.
public struct ImportedCloudConfig: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case azure(AzureVoiceConfig)
        case unsupported(UnsupportedReason)
    }

    /// `_TTSConfigID`, or a hash of the stored JSON when the file had none.
    public let id: String
    public let name: String
    public let group: String?
    public let kind: Kind
    /// The subscription key (for other shapes: the first secret-looking header value).
    /// It stands where `SecretRedaction.placeholder` is in `storedJSON`.
    public let secret: String?
    /// Every other secret taken out of the config: `extraSecrets[n - 1]` stands where
    /// `SecretRedaction.placeholder(n)` is in `storedJSON`.
    public let extraSecrets: [JSONValue]
    /// The original object with every secret found replaced by a placeholder.
    public let storedJSON: JSONValue
    /// Host of the first request step, for the import confirmation screen.
    public let destinationHost: String?

    public init(
        id: String, name: String, group: String?, kind: Kind, secret: String?,
        extraSecrets: [JSONValue] = [], storedJSON: JSONValue, destinationHost: String?
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.kind = kind
        self.secret = secret
        self.extraSecrets = extraSecrets
        self.storedJSON = storedJSON
        self.destinationHost = destinationHost
    }

    /// Everything that belongs in this config's Keychain item.
    public var secrets: ConfigSecrets {
        ConfigSecrets(primary: secret, others: extraSecrets)
    }

    public var azure: AzureVoiceConfig? {
        if case let .azure(config) = kind { config } else { nil }
    }

    public var unsupportedReason: UnsupportedReason? {
        if case let .unsupported(reason) = kind { reason } else { nil }
    }
}

// The secret must never reach a log through print, string interpolation or dump.
extension ImportedCloudConfig: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        let kindText = switch kind {
        case let .azure(config): "azure(\(config.voice)@\(config.host))"
        case let .unsupported(reason): "unsupported(\(reason))"
        }
        let extra = extraSecrets.isEmpty ? "" : " + \(extraSecrets.count) more"
        return "ImportedCloudConfig(id: \(id), name: \(name), kind: \(kindText), secret: \(secret == nil ? "none" : "<redacted>")\(extra))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(
            self,
            children: [
                "id": id, "name": name, "group": group as Any, "kind": kind,
                "secret": secret == nil ? "none" : "<redacted>",
                "extraSecrets": extraSecrets.count,
                "storedJSON": storedJSON, "destinationHost": destinationHost as Any,
            ],
            displayStyle: .struct
        )
    }
}
