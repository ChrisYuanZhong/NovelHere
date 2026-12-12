import Foundation
import Testing
@testable import TTSConfig

enum Fixture {
    /// The fake key inside azure-sample.json.
    static let fakeKey = "REDACTED_TEST_KEY_0000000000000000"

    static func data(_ name: String) throws -> Data {
        let directory = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        return try Data(contentsOf: directory.appendingPathComponent(name))
    }

    static func sampleData() throws -> Data { try data("azure-sample.json") }

    static func sample() throws -> JSONValue { try JSONValue.parse(sampleData()) }

    /// The sample with some paths replaced (nil removes the key).
    static func sample(_ changes: ([JSONPathKey], JSONValue?)...) throws -> JSONValue {
        var json = try sample()
        for (path, value) in changes { json.set(value, at: path) }
        return json
    }

    /// The sample with another SSML body template.
    static func sample(template: String) throws -> JSONValue {
        try sample((Path.template, .string(template)))
    }
}

enum Path {
    static let step: [JSONPathKey] = ["ttsHandles", 0]
    static let url: [JSONPathKey] = step + ["url"]
    static let script: [JSONPathKey] = step + ["params", "text", 0]
    static let template: [JSONPathKey] = step + ["params", "text", 1]
    static let stepHeaders: [JSONPathKey] = step + ["httpConfigs", "headers"]
    static let keyHeader: [JSONPathKey] = stepHeaders + ["ocp-apim-subscription-key"]
}

/// What the stored-row reader makes of `json`, read back from its text as a row is.
func readStored(_ json: JSONValue) throws -> StoredConfigReader.Kind {
    StoredConfigReader.classify(try JSONValue.parse(json.serialized()))
}

extension StoredConfigReader.Kind {
    var azure: AzureVoiceConfig? {
        if case let .azure(config) = self { config } else { nil }
    }

    var unsupportedReason: UnsupportedReason? {
        if case let .unsupported(reason) = self { reason } else { nil }
    }
}

// The fixtures' variants are made by editing the sample (the app never edits a row's JSON:
// the editor writes it again whole).
extension JSONValue {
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

func speak(_ inner: String, attributes: String = "xml:lang=\"zh-CN\"") -> String {
    "<speak version=\"1.0\" xmlns=\"http://www.w3.org/2001/10/synthesis\" "
        + "xmlns:mstts=\"https://www.w3.org/2001/mstts\" \(attributes)>\(inner)</speak>"
}

func plainConfig(voice: String = "zh-CN-XiaoxiaoNeural") -> AzureVoiceConfig {
    AzureVoiceConfig(region: "westus", voice: voice, language: "zh-CN")
}

func styledConfig() -> AzureVoiceConfig {
    AzureVoiceConfig(
        region: "eastasia", voice: "zh-CN-XiaoxiaoNeural", language: "zh-CN",
        style: "cheerful", styleDegree: "2", role: "Girl", pitch: "+5%", serverRate: "+10%")
}
