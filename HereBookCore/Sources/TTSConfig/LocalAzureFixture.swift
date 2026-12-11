#if DEBUG
    import Foundation

    /// DEBUG builds and tests only (decision 87): the Azure voices of a config file in the
    /// stored-config format whose key header holds a real key, the gitignored
    /// `TestFixtures/azure-tts.local.json`. It seeds the simulator (`-HBAddAzureVoice`, which
    /// adds each voice with Add Voice) and gives the live tests their voice. A fixture
    /// loader, not an import: no preview, no commit, no scan, no screen.
    ///
    /// Each config is read with `StoredConfigReader`; its key is the value of its
    /// `Ocp-Apim-Subscription-Key` header (the step's, else the config's). Nothing of the file
    /// may be logged: a voice prints its key redacted.
    public enum LocalAzureFixture {
        public struct Voice: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
            /// `_TTSName`, else the voice's name.
            public let name: String
            public let config: AzureVoiceConfig
            public let key: String

            public var description: String { "LocalAzureFixture.Voice(name: \(name), voice: \(config.voice), key: <redacted>)" }
            public var debugDescription: String { description }
            public var customMirror: Mirror { Mirror(self, children: ["voice": description], displayStyle: .struct) }
        }

        /// The configs of `data` (one object or an array of them) that read as Azure and
        /// have a key, in the file's order. Nothing for a file that isn't JSON.
        public static func voices(in data: Data) -> [Voice] {
            guard let json = try? JSONValue.parse(data) else { return [] }
            let objects: [JSONValue] = switch json {
            case .object: [json]
            case let .array(items): items.filter { $0.objectValue != nil }
            default: []
            }
            return objects.compactMap { object in
                guard case let .azure(config) = StoredConfigReader.classify(object) else { return nil }
                var headers = StoredConfigReader.headers(of: object)
                headers.merge(StoredConfigReader.headers(of: object[path: ["ttsHandles", 0]])) { _, step in step }
                guard let key = headers["ocp-apim-subscription-key"]?.looseString?.trimmed.nonEmpty else { return nil }
                let name = object["_TTSName"]?.looseString?.trimmed.nonEmpty ?? config.voice
                return Voice(name: name, config: config, key: key)
            }
        }
    }
#endif
